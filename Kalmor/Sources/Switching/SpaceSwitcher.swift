import AppKit
import CoreGraphics

enum SwitchMethod: String {
    case focusWindow       // focuses the window the user was in — macOS goes straight to its Space, one animation
    case instantDockSwipe  // high-velocity synthetic trackpad DockSwipe — instant, zero animation, SIP-safe
    case desktopShortcut   // posts the user's "Switch to Desktop N" shortcut — direct, one animation
    case arrowShortcut     // posts ⌃← / ⌃→ |n| times — works for full-screen spaces too
    case cgsPrivate        // CGSManagedDisplaySetCurrentSpace — instant but glitchy, opt-in
}

struct ShortcutStatus {
    let desktopShortcutsEnabled: Int   // contiguous Desktop 1…N shortcuts enabled
    let arrowsEnabled: Bool
    let desktopsNeeded: Int            // number of regular desktops currently present

    var allGood: Bool { arrowsEnabled && desktopShortcutsEnabled >= min(desktopsNeeded, 16) }
}

/// Switches Spaces back. Preferred: synthesise the Mission Control keyboard shortcut via CGEvent
/// (public API, real Dock animation, identical to the user pressing it). Fallback: private CGS.
final class SpaceSwitcher {
    private let cgs: CGSPrivate
    private(set) var hotKeys = SymbolicHotKeys.load()
    private(set) var instantSwipeSuccesses = 0
    private(set) var instantSwipeFailures = 0
    private(set) var instantSwipeAutoDisabled =
        // macOS 27 ignores this form of the synthetic swipe; trying it only delays the switch-back.
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
        || UserDefaults.standard.string(forKey: SpaceSwitcher.swipeDisabledKey) == ProcessInfo.processInfo.operatingSystemVersionString
    /// Holds the macOS version the instant swipe was found not to work on; a macOS update tries it again.
    private static let swipeDisabledKey = "instantSwipeDisabledOnOS"

    // Undocumented CGEvent fields for DockSwipe (InstantSpaceSwitcher technique, works with SIP enabled).
    private static let kCGSEventTypeField            = CGEventField(rawValue: 55)
    private static let kCGEventGestureHIDType        = CGEventField(rawValue: 110)
    private static let kCGEventGestureSwipeMotion    = CGEventField(rawValue: 123)
    private static let kCGEventGestureSwipeProgress  = CGEventField(rawValue: 124)
    private static let kCGEventGestureSwipeVelocityX = CGEventField(rawValue: 129)
    private static let kCGEventGesturePhase          = CGEventField(rawValue: 132)

    private static let kCGEventDockControl: Int64       = 30
    private static let kIOHIDEventTypeDockSwipe: Int64  = 23
    private static let kCGGestureMotionHorizontal: Int64 = 1
    private static let kCGSGesturePhaseBegan: Int64     = 1
    private static let kCGSGesturePhaseEnded: Int64     = 4

    init(cgs: CGSPrivate = .shared) { self.cgs = cgs; cgs.warmUp() }

    var instantSwipeStatusText: String {
        let total = instantSwipeSuccesses + instantSwipeFailures
        if instantSwipeAutoDisabled {
            return "Instant swipe: auto-disabled (0/\(total) worked, using shortcuts)"
        }
        return "Instant swipe: \(instantSwipeSuccesses)/\(total) worked"
    }

    func recordInstantSwipeResult(succeeded: Bool) {
        if succeeded {
            instantSwipeSuccesses += 1
        } else {
            instantSwipeFailures += 1
            if instantSwipeSuccesses == 0 && instantSwipeFailures >= 3 {
                instantSwipeAutoDisabled = true
                UserDefaults.standard.set(ProcessInfo.processInfo.operatingSystemVersionString, forKey: Self.swipeDisabledKey)
                Log.switcher.notice("disabling instantDockSwipe: never succeeded on this macOS; using keyboard shortcuts")
            }
        }
    }

    func reloadHotKeys() { hotKeys = SymbolicHotKeys.load() }

    func status(for snapshot: SpacesSnapshot?) -> ShortcutStatus {
        reloadHotKeys()
        let desktops = snapshot?.displays.reduce(0) { $0 + $1.spaces.filter { $0.kind == .desktop }.count } ?? 1
        return ShortcutStatus(desktopShortcutsEnabled: hotKeys.enabledDesktopShortcutCount,
                              arrowsEnabled: hotKeys.moveLeft != nil && hotKeys.moveRight != nil,
                              desktopsNeeded: desktops)
    }

    /// Windows as the window server lists them, front to back. Never asks the apps themselves, so a busy
    /// app cannot stall this. `withSpaces` adds which Spaces each of `pid`'s windows is on.
    func windows(onScreenOnly: Bool, spacesFor pid: pid_t? = nil) -> [WindowCandidate] {
        let opts: CGWindowListOption = onScreenOnly ? [.optionOnScreenOnly, .excludeDesktopElements] : [.optionAll, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { w in
            guard let owner = w[kCGWindowOwnerPID as String] as? pid_t,
                  let id = w[kCGWindowNumber as String] as? CGWindowID,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
            return WindowCandidate(id: id, pid: owner, layer: w[kCGWindowLayer as String] as? Int ?? 0,
                                   width: Double(b["Width"] ?? 0), height: Double(b["Height"] ?? 0),
                                   spaces: owner == pid ? cgs.spaces(forWindow: id) : [])
        }
    }

    /// The window to focus so that macOS goes straight to `target` (see `WindowPicker.leading`).
    func windowLeading(_ app: NSRunningApplication, to target: CGSSpaceID, from current: CGSSpaceID) -> CGWindowID? {
        let pid = app.processIdentifier
        return WindowPicker.leading(windows(onScreenOnly: false, spacesFor: pid), pid: pid, to: target, from: current)
    }

    /// The app's frontmost window on the Space being shown.
    func frontWindow(of app: NSRunningApplication) -> CGWindowID? {
        WindowPicker.front(windows(onScreenOnly: true), pid: app.processIdentifier)
    }

    func focusWindow(_ id: CGWindowID, pid: pid_t) -> Bool {
        Log.switcher.info("focusing window \(id) of pid \(pid)")
        return cgs.focusWindow(id, pid: pid)
    }

    /// Ordered list of methods that can reach `target` from `current`. Call `perform` with one of them.
    func candidateMethods(to target: SpaceInfo, from current: SpaceInfo?,
                          allowInstantSwipe: Bool, allowCGS: Bool) -> [SwitchMethod] {
        reloadHotKeys()
        var methods: [SwitchMethod] = []
        if allowInstantSwipe, !instantSwipeAutoDisabled,
           let current, current.displayID == target.displayID, current.indexOnDisplay != target.indexOnDisplay {
            methods.append(.instantDockSwipe)
        }
        if target.kind == .desktop, let n = target.desktopNumber, hotKeys.desktopShortcut(n) != nil {
            methods.append(.desktopShortcut)
        }
        if let current, current.displayID == target.displayID, current.indexOnDisplay != target.indexOnDisplay {
            let goingLeft = target.indexOnDisplay < current.indexOnDisplay
            if (goingLeft ? hotKeys.moveLeft : hotKeys.moveRight) != nil { methods.append(.arrowShortcut) }
        }
        if allowCGS { methods.append(.cgsPrivate) }
        return methods
    }

    /// Execute a method. Returns false if it could not even be attempted.
    @discardableResult
    func perform(_ method: SwitchMethod, to target: SpaceInfo, from current: SpaceInfo?) -> Bool {
        switch method {
        case .instantDockSwipe:
            guard let current, current.displayID == target.displayID,
                  current.indexOnDisplay != target.indexOnDisplay else { return false }
            let left = target.indexOnDisplay < current.indexOnDisplay
            Log.switcher.info("posting instant DockSwipe \(left ? "←" : "→", privacy: .public) (index \(current.indexOnDisplay) → \(target.indexOnDisplay))")
            return postInstantDockSwipe(goingLeft: left)

        case .desktopShortcut:
            guard let n = target.desktopNumber, let hk = hotKeys.desktopShortcut(n) else { return false }
            Log.switcher.info("posting Desktop \(n) shortcut \(hk.description, privacy: .public)")
            return postKey(hk)

        case .arrowShortcut:
            // ONE step per call; the controller walks step by step and recomputes after each landing.
            guard let current, current.displayID == target.displayID,
                  current.indexOnDisplay != target.indexOnDisplay else { return false }
            let left = target.indexOnDisplay < current.indexOnDisplay
            guard let hk = left ? hotKeys.moveLeft : hotKeys.moveRight else { return false }
            Log.switcher.info("posting \(left ? "⌃←" : "⌃→", privacy: .public) (index \(current.indexOnDisplay) → \(target.indexOnDisplay)) \(hk.description, privacy: .public)")
            return postKey(hk)

        case .focusWindow:
            return false   // needs the window to focus; see `focusWindow(_:pid:)`

        case .cgsPrivate:
            Log.switcher.info("CGSManagedDisplaySetCurrentSpace(\(target.id)) on \(target.displayID, privacy: .public)")
            return cgs.setCurrentSpace(target.id, onDisplay: target.displayID)
        }
    }

    /// Post a high-velocity synthetic DockSwipe gesture (bypasses the ~700ms slide animation).
    private func postInstantDockSwipe(goingLeft: Bool) -> Bool {
        guard let fType = Self.kCGSEventTypeField,
              let fHID = Self.kCGEventGestureHIDType,
              let fMotion = Self.kCGEventGestureSwipeMotion,
              let fProgress = Self.kCGEventGestureSwipeProgress,
              let fVelocity = Self.kCGEventGestureSwipeVelocityX,
              let fPhase = Self.kCGEventGesturePhase,
              let began = CGEvent(source: nil),
              let ended = CGEvent(source: nil) else {
            Log.switcher.error("could not create DockSwipe CGEvent")
            return false
        }

        let natural = (CFPreferencesCopyAppValue("com.apple.swipescrolldirection" as CFString, kCFPreferencesAnyApplication) as? Bool) ?? true
        // With natural scrolling ON, positive X swipes move to the left Space, negative X moves right.
        let sign: Double = (goingLeft == natural) ? 1.0 : -1.0

        for (event, phase) in [(began, Self.kCGSGesturePhaseBegan), (ended, Self.kCGSGesturePhaseEnded)] {
            event.setIntegerValueField(fType, value: Self.kCGEventDockControl)
            event.setIntegerValueField(fHID, value: Self.kIOHIDEventTypeDockSwipe)
            event.setIntegerValueField(fMotion, value: Self.kCGGestureMotionHorizontal)
            event.setDoubleValueField(fProgress, value: sign)
            event.setDoubleValueField(fVelocity, value: sign * 9999.0)
            event.setIntegerValueField(fPhase, value: phase)
            event.setIntegerValueField(.eventSourceUserData, value: UserInputMonitor.syntheticMarker)
        }
        began.post(tap: .cghidEventTap)
        ended.post(tap: .cghidEventTap)
        return true
    }

    /// Post key down + up with exactly the modifiers System Settings stored, tagged as synthetic.
    private func postKey(_ hk: SymbolicHotKey) -> Bool {
        guard let src = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: src, virtualKey: hk.keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: hk.keyCode, keyDown: false) else {
            Log.switcher.error("could not create CGEvent")
            return false
        }
        for e in [down, up] {
            e.flags = hk.modifiers
            e.setIntegerValueField(.eventSourceUserData, value: UserInputMonitor.syntheticMarker)
        }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }
}
