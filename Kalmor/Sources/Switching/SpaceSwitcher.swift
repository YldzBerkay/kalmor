import AppKit
import CoreGraphics
import Darwin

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
        UserDefaults.standard.string(forKey: SpaceSwitcher.swipeDisabledKey) == ProcessInfo.processInfo.operatingSystemVersionString
    /// Holds the macOS version the instant swipe was found not to work on; a macOS update tries it again.
    private static let swipeDisabledKey = "instantSwipeDisabledOnOS_v2"
    /// Called right before posting synthetic DockSwipe events so the input monitor ignores them.
    var onBeforeSyntheticDockSwipe: ((Int) -> Void)?

    // Undocumented CGEvent fields for DockSwipe (InstantSpaceSwitcher technique, works with SIP enabled).
    private static let kCGSEventTypeField              = CGEventField(rawValue: 55)
    private static let kCGEventGestureHIDType          = CGEventField(rawValue: 110)
    private static let kCGEventGestureSwipeMask        = CGEventField(rawValue: 115)
    private static let kCGEventGestureSwipeMotion      = CGEventField(rawValue: 123)
    private static let kCGEventGestureSwipeProgress    = CGEventField(rawValue: 124)
    private static let kCGEventGestureSwipePositionX   = CGEventField(rawValue: 125)
    private static let kCGEventGestureSwipePositionY   = CGEventField(rawValue: 126)
    private static let kCGEventGestureSwipeVelocityX   = CGEventField(rawValue: 129)
    private static let kCGEventGestureSwipeVelocityY   = CGEventField(rawValue: 130)
    private static let kCGEventGesturePhase            = CGEventField(rawValue: 132)
    private static let kCGEventGesturePhaseAlias       = CGEventField(rawValue: 134)
    private static let kCGEventGestureZoomDeltaY       = CGEventField(rawValue: 138)
    private static let kCGEventSourceUnixPIDAlias      = CGEventField(rawValue: 169)

    private static let kCGEventGesture: Int64           = 29
    private static let kCGEventDockControl: Int64       = 30
    private static let kIOHIDEventTypeDockSwipe: Int64  = 23
    private static let kCGGestureMotionHorizontal: Int64 = 1
    private static let kCGSGesturePhaseBegan: Int64     = 1
    private static let kCGSGesturePhaseChanged: Int64   = 2
    private static let kCGSGesturePhaseEnded: Int64     = 4

    private static let requiresModernDockSwipe = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27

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
            let steps = abs(target.indexOnDisplay - current.indexOnDisplay)
            Log.switcher.info("posting instant DockSwipe \(left ? "←" : "→", privacy: .public) ×\(steps) (index \(current.indexOnDisplay) → \(target.indexOnDisplay))")
            return postInstantDockSwipe(goingLeft: left, steps: steps)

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

    /// Post high-velocity synthetic DockSwipe gesture(s) (bypasses the ~700ms slide animation).
    /// On macOS 27+, attaches the required field-4205 serialized IOHIDEvent payload and a companion
    /// type-29 gesture event (InstantSpaceSwitcher PR #99/#102).
    private func postInstantDockSwipe(goingLeft: Bool, steps: Int = 1) -> Bool {
        let count = max(1, steps)
        let phases = [Self.kCGSGesturePhaseBegan, Self.kCGSGesturePhaseChanged, Self.kCGSGesturePhaseEnded]
        // Only macOS 27's deserialized events may lose userData/sourcePid; on macOS <= 26 syntheticMarker is preserved.
        if Self.requiresModernDockSwipe {
            onBeforeSyntheticDockSwipe?(count * phases.count)
        }

        let natural = (CFPreferencesCopyAppValue("com.apple.swipescrolldirection" as CFString, kCFPreferencesAnyApplication) as? Bool) ?? true
        for _ in 0..<count {
            for phase in phases {
                if Self.requiresModernDockSwipe {
                    guard postModernDockSwipePhase(phase, goingLeft: goingLeft, natural: natural) else { return false }
                } else {
                    guard postLegacyDockSwipePhase(phase, goingLeft: goingLeft, natural: natural, steps: count) else { return false }
                }
            }
        }
        return true
    }

    /// Pre-macOS 27 bare DockControl gesture event posted to `.cgSessionEventTap`.
    private func postLegacyDockSwipePhase(_ phase: Int64, goingLeft: Bool, natural: Bool, steps: Int) -> Bool {
        guard let fType = Self.kCGSEventTypeField,
              let fHID = Self.kCGEventGestureHIDType,
              let fMotion = Self.kCGEventGestureSwipeMotion,
              let fProgress = Self.kCGEventGestureSwipeProgress,
              let fVelX = Self.kCGEventGestureSwipeVelocityX,
              let fVelY = Self.kCGEventGestureSwipeVelocityY,
              let fPhase = Self.kCGEventGesturePhase,
              let event = CGEvent(source: nil) else {
            Log.switcher.error("could not create legacy DockSwipe CGEvent")
            return false
        }
        // With natural scrolling ON, positive X swipes move to the left Space, negative X moves right.
        let sign: Double = (goingLeft == natural) ? 1.0 : -1.0
        let vel = sign * 2000.0 * Double(steps)
        event.setIntegerValueField(fType, value: Self.kCGEventDockControl)
        event.setIntegerValueField(fHID, value: Self.kIOHIDEventTypeDockSwipe)
        event.setIntegerValueField(fPhase, value: phase)
        event.setDoubleValueField(fProgress, value: sign * 0.000016)
        event.setIntegerValueField(fMotion, value: Self.kCGGestureMotionHorizontal)
        event.setDoubleValueField(fVelX, value: vel)
        event.setDoubleValueField(fVelY, value: vel)
        event.setIntegerValueField(.eventSourceUserData, value: UserInputMonitor.syntheticMarker)
        event.post(tap: .cgSessionEventTap)
        return true
    }

    /// macOS 27+ DockControl gesture with field-4205 serialized IOHIDEvent payload + type-29 companion.
    private func postModernDockSwipePhase(_ phase: Int64, goingLeft: Bool, natural: Bool) -> Bool {
        guard let fType = Self.kCGSEventTypeField,
              let fHID = Self.kCGEventGestureHIDType,
              let fMotion = Self.kCGEventGestureSwipeMotion,
              let fProgress = Self.kCGEventGestureSwipeProgress,
              let fPosX = Self.kCGEventGestureSwipePositionX,
              let fVelX = Self.kCGEventGestureSwipeVelocityX,
              let fPhase = Self.kCGEventGesturePhase,
              let fPhaseAlias = Self.kCGEventGesturePhaseAlias,
              let fZoomY = Self.kCGEventGestureZoomDeltaY,
              let fPIDAlias = Self.kCGEventSourceUnixPIDAlias,
              let raw = CGEvent(source: nil),
              let companion = CGEvent(source: nil) else {
            Log.switcher.error("could not create modern DockSwipe CGEvent")
            return false
        }

        // On macOS 27 right is negative and left is positive, flipped again when natural scrolling is off.
        let sign: Double = (goingLeft == natural) ? 1.0 : -1.0

        raw.setIntegerValueField(fType, value: Self.kCGEventDockControl)
        raw.setIntegerValueField(fHID, value: Self.kIOHIDEventTypeDockSwipe)
        raw.setIntegerValueField(fPhase, value: phase)
        raw.setIntegerValueField(fMotion, value: Self.kCGGestureMotionHorizontal)
        raw.setDoubleValueField(fProgress, value: sign * 0.000016)
        raw.setIntegerValueField(fPhaseAlias, value: phase)
        raw.setDoubleValueField(fZoomY, value: 3.0)
        raw.setDoubleValueField(fPIDAlias, value: Double(mach_absolute_time()))
        raw.setDoubleValueField(fPosX, value: 0.1)
        if phase == Self.kCGSGesturePhaseEnded {
            raw.setDoubleValueField(fVelX, value: sign * 9999.0)
        }
        raw.setIntegerValueField(.eventSourceUserData, value: UserInputMonitor.syntheticMarker)

        guard let augmented = Self.augmentDockSwipeEvent(raw) else {
            Log.switcher.error("failed to augment macOS 27 DockSwipe event with IOHID payload")
            return false
        }
        augmented.setIntegerValueField(.eventSourceUserData, value: UserInputMonitor.syntheticMarker)

        companion.setIntegerValueField(fType, value: Self.kCGEventGesture)
        companion.setIntegerValueField(.eventSourceUserData, value: UserInputMonitor.syntheticMarker)

        augmented.post(tap: .cgSessionEventTap)
        companion.post(tap: .cgSessionEventTap)
        return true
    }

    private static func doubleToFixed1616(_ val: Double) -> Int32 {
        let fixed = Int32(clamping: Int64(val * 65536.0))
        if fixed == 0 && val != 0.0 { return val > 0.0 ? 1 : -1 }
        return fixed
    }

    /// Appends CGEvent serialization field 4205 (`IOHIDSystemQueueElementHeader` + fluid touch + optional velocity)
    /// so macOS 27's `indirectGestureProcessor` accepts the synthetic DockSwipe.
    private static func augmentDockSwipeEvent(_ event: CGEvent) -> CGEvent? {
        guard let cfData = event.data else { return nil }
        let orig = cfData as Data
        // Format version 2 header: 00 00 00 02
        guard orig.count >= 4, orig[0] == 0, orig[1] == 0, orig[2] == 0, orig[3] == 2 else { return nil }

        let phase = kCGEventGesturePhase.map { event.getIntegerValueField($0) } ?? 0
        let motion = kCGEventGestureSwipeMotion.map { event.getIntegerValueField($0) } ?? 0
        let progress = kCGEventGestureSwipeProgress.map { event.getDoubleValueField($0) } ?? 0
        let posX = kCGEventGestureSwipePositionX.map { event.getDoubleValueField($0) } ?? 0
        let posY = kCGEventGestureSwipePositionY.map { event.getDoubleValueField($0) } ?? 0
        let velX = kCGEventGestureSwipeVelocityX.map { event.getDoubleValueField($0) } ?? 0
        let velY = kCGEventGestureSwipeVelocityY.map { event.getDoubleValueField($0) } ?? 0
        let swipeMask = kCGEventGestureSwipeMask.map { event.getIntegerValueField($0) } ?? 0

        let includeVelocity = (velX != 0.0 || velY != 0.0 || phase == kCGSGesturePhaseEnded)
        let eventCount: UInt32 = includeVelocity ? 2 : 1
        let ts = event.timestamp != 0 ? event.timestamp : mach_absolute_time()

        var payload = Data(capacity: includeVelocity ? 96 : 68)
        func appendLE<T: FixedWidthInteger>(_ v: T) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { payload.append(contentsOf: $0) }
        }

        // IOHIDSystemQueueElementHeader (28 bytes)
        appendLE(UInt64(ts))
        appendLE(UInt64(0))         // sender_id
        appendLE(UInt32(0))         // options
        appendLE(UInt32(0))         // attribute_length
        appendLE(eventCount)

        // IOHIDFluidTouchGestureData (40 bytes)
        appendLE(UInt32(40))                                // base.size
        appendLE(UInt32(23))                                // base.type = kIOHIDEventTypeFluidTouchGesture
        appendLE(UInt32((phase & 0xFF) << 24))              // base.options
        payload.append(contentsOf: [0, 0, 0, 0])            // depth=0, reserved[3]
        appendLE(doubleToFixed1616(posX))
        appendLE(doubleToFixed1616(posY))
        appendLE(Int32(0))                                  // position_z
        appendLE(UInt32(truncatingIfNeeded: swipeMask))
        appendLE(UInt16(truncatingIfNeeded: motion))
        appendLE(UInt16(3))                                 // kIOHIDGestureFlavorDockPrimary
        appendLE(doubleToFixed1616(progress))

        if includeVelocity {
            // IOHIDVelocityEventData (28 bytes)
            appendLE(UInt32(28))                            // base.size
            appendLE(UInt32(9))                             // base.type = kIOHIDEventTypeVelocity
            appendLE(UInt32(0))                             // base.options
            payload.append(contentsOf: [1, 0, 0, 0])        // depth=1, reserved[3]
            appendLE(doubleToFixed1616(velX))
            appendLE(doubleToFixed1616(velY))
            appendLE(Int32(0))                              // velocity_z
        }

        var combined = Data(capacity: orig.count + 4 + payload.count)
        combined.append(orig)
        // 4-byte tag: big-endian payload length, big-endian field ID 4205
        combined.append(UInt8((payload.count >> 8) & 0xFF))
        combined.append(UInt8(payload.count & 0xFF))
        combined.append(UInt8((4205 >> 8) & 0xFF))
        combined.append(UInt8(4205 & 0xFF))
        combined.append(payload)

        return CGEvent(withDataAllocator: kCFAllocatorDefault, data: combined as CFData)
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
