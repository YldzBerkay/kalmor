import AppKit
import Carbon
import CoreGraphics

/// What kind of physical input we saw last.
enum InputKind: String {
    // "Navigation" inputs: strong evidence that the user WANTS to change Space.
    case spaceShortcut      // ⌃←/⌃→, ⌃1…, any enabled Mission Control shortcut
    case missionControlKey  // dedicated F3/Mission Control key
    case appSwitcher        // ⌘Tab / ⌘`
    case launcherConfirm    // Return shortly after Spotlight / Raycast / Alfred hotkey
    case finderOpen         // double-click in Finder
    case windowDismiss      // ⌘W / ⌘H / ⌘Q / ⌘M — macOS focuses the window underneath
    case trackpadSwipe      // 3/4-finger horizontal swipe between Spaces (dock swipe gesture)
    case systemUIClick      // click on Dock, Mission Control, Notification Center, Spotlight, Menu Bar
    // Generic inputs: the user is active, but these also happen right before app-triggered jumps
    // (e.g. clicking a link that opens a browser window on another Space).
    case globalHotkey       // ⌃/⌥/F-key combo (e.g. iTerm2 hotkey window, Raycast)
    case click
    case key
    case scroll

    var isNavigation: Bool {
        switch self {
        case .spaceShortcut, .missionControlKey, .appSwitcher, .launcherConfirm, .finderOpen, .windowDismiss, .trackpadSwipe, .systemUIClick: return true
        case .globalHotkey, .click, .key, .scroll: return false
        }
    }

    var isLaunchIntent: Bool {
        switch self {
        case .launcherConfirm, .finderOpen, .systemUIClick, .missionControlKey: return true
        default: return false
        }
    }
}

struct InputStamp { let kind: InputKind; let time: TimeInterval; let detail: String }

/// Listen-only CGEventTap that timestamps user input. It never modifies or blocks events.
///
/// Synthetic events posted by Kalmor carry `syntheticMarker` in `eventSourceUserData` and are ignored,
/// so our own switch-back keystrokes never count as user input.
final class UserInputMonitor {
    static let syntheticMarker: Int64 = 0x5347_5244 // "SGRD"

    private(set) var lastNavigation: InputStamp?
    private(set) var lastLaunchIntent: InputStamp?
    private(set) var lastAny: InputStamp?
    private(set) var lastClickLocation: CGPoint?
    private(set) var lastClickTime: TimeInterval = -.infinity
    private(set) var lastLeftClickTime: TimeInterval = -.infinity
    private(set) var lastNotificationZoneClickTime: TimeInterval = -.infinity
    private(set) var lastClickPID: pid_t?
    private(set) var lastGlobalHotkeyTime: TimeInterval = -.infinity
    /// Return / Enter, e.g. opening a link from the keyboard or running `open <url>` in a terminal.
    private(set) var lastReturnKeyTime: TimeInterval = -.infinity
    var hotKeys = SymbolicHotKeys.load()

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    /// The tap runs on its own thread, so nothing that keeps the main thread busy (a slow accessibility
    /// answer from an app that is still launching) can make macOS switch the tap off for not responding.
    /// That thread only stamps each event with its arrival time and hands it to the main thread, where
    /// all the state below lives; nothing else is touched off the main thread except `shared`.
    private static let tapThread = TapThread()
    /// The little state the tap thread and the main thread both use.
    private let shared = SharedTapState()
    private var lastLauncherHotkey: TimeInterval = -.infinity
    private var lastFinderClickTime: TimeInterval = -.infinity
    /// Last left click that landed on a Finder window (a file about to be opened, an Open With menu).
    private var lastFinderWindowClickTime: TimeInterval = -.infinity
    func timeSinceFinderWindowClick(at t: TimeInterval = now()) -> TimeInterval { t - lastFinderWindowClickTime }
    private var lastGestureLog: TimeInterval = 0
    private let windowLookupQueue = DispatchQueue(label: "dev.kalmor.windowLookup", qos: .userInteractive)

    // Raw CGEventType values that have no Swift case (NSEventTypeGesture=29, Magnify/DockControl=30, Swipe=31).
    private static let gestureTypes: [UInt32] = [29, 30, 31]
    /// CGEvent field carrying the IOHIDEventType of a gesture; 23 = kIOHIDEventTypeDockSwipe (Space swipe).
    private static let gestureHIDTypeField = CGEventField(rawValue: 110)
    private static let hidDockSwipe: Int64 = 23
    /// Gesture phase (1 began, 2 changed, 4 ended, 8 cancelled) and cumulative progress of a Dock swipe.
    private static let gesturePhaseField = CGEventField(rawValue: 132)
    private static let gestureProgressField = CGEventField(rawValue: 124)
    private var swipes = SwipeTracker()
    private var lastSwipePhaseLogged: Int64 = -1
    private var swipeSawBegan = false
    private var swipePhasesTrusted = false
    /// Synthetic DockSwipe events posted by SpaceSwitcher that will re-enter our tap (macOS 27 strips userData).
    private var expectedSyntheticDockSwipes = 0
    private var syntheticDockSwipeExpires: TimeInterval = -.infinity

    /// Tell the monitor that Kalmor is about to post `count` synthetic DockSwipe events (macOS 27).
    /// Posted `.cgSessionEventTap` events re-enter our tap within milliseconds, so keep a tight 200 ms window.
    func expectSyntheticDockSwipes(_ count: Int) {
        expectedSyntheticDockSwipes += count
        syntheticDockSwipeExpires = now() + 0.20
    }

    /// A Space swipe is under way, or one has finished and its Space change hasn't arrived yet.
    func hasPendingSwipe(at t: TimeInterval = now()) -> Bool { swipes.hasPending(at: t) }
    /// A Space change of `steps` Spaces happened: true if a swipe caused it (and uses that swipe up).
    func consumeSwipe(steps: Int, at t: TimeInterval) -> Bool { swipes.consume(steps: steps, at: t) }

    private static let systemUIOwners: Set<String> = [
        "Dock", "Notification Center", "NotificationCenter",
        "UserNotificationCenter", "NotificationCenterUI", "NotificationCenterHelper",
        "Spotlight", "WindowManager", "Control Center", "SystemUIServer"
    ]

    var isRunning: Bool { tap != nil }

    private var healthTimer: Timer?
    /// When the current tap was installed; input from before then can't have reached it.
    private var tapInstalledAt: TimeInterval = -.infinity
    private var lastDeafRestart: TimeInterval = -.infinity
    private var deafLogged = false
    /// Last time the tap saw one of Kalmor's own synthetic events.
    private var lastSyntheticHeard: TimeInterval = -.infinity
    /// Last time the tap was known to be missing input (switched off by macOS, or found deaf).
    private var lastBlindAt: TimeInterval = -.infinity
    /// Input from just before and during a blind spell is lost, so "no input seen" proves nothing for a while.
    private static let blindGrace: TimeInterval = 3.0
    /// Last time secure input was seen on; keystrokes typed under it never reach the tap.
    private var lastSecureInput: TimeInterval = -.infinity

    /// True only when the tap exists, is enabled, AND is actually hearing the user.
    ///
    /// macOS can disable the tap (secure input, e.g. a password field) and a re-enabled tap may stay deaf.
    /// A deaf tap makes every app switch look automatic, so the guard would fight the user's own clicks.
    /// Compare against the system's hardware-only idle counters: if the user clicked or typed recently
    /// but the tap saw nothing, report unhealthy (the guard then lets everything through) and rebuild the tap.
    var isHealthy: Bool {
        guard let tap else { return false }
        if !CGEvent.tapIsEnabled(tap: tap) {
            lastBlindAt = now()
            CGEvent.tapEnable(tap: tap, enable: true)
            if !CGEvent.tapIsEnabled(tap: tap) { recoverDeafTap(reason: "tap stays disabled"); return false }
        }
        // Every hardware input type the tap listens for, scrolling included: a user who only scrolls or
        // swipes would otherwise never reveal a deaf tap. While secure input is on (a password field),
        // keystrokes never reach any tap but still move the HID counter, so leave keyDown out then, and
        // for the 30 s window after, when the last keystroke counted may still be one the tap never got.
        if IsSecureEventInputEnabled() { lastSecureInput = now() }
        var watched: [CGEventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        if now() - lastSecureInput > 30 { watched.append(.keyDown) }
        let sysLast = watched
            .map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }
            .min() ?? .infinity
        let seen = min(timeSinceLeftClick(), timeSinceAny(), now() - lastSyntheticHeard, now() - shared.lastHeard)
        // Only input that happened after this tap was installed can prove it deaf.
        if sysLast < 30, sysLast < now() - tapInstalledAt - 0.5, seen - sysLast > 1.5 {
            recoverDeafTap(reason: String(format: "user input %.1fs ago, tap last heard %.1fs ago", sysLast, seen))
            return false
        }
        if now() - lastBlindAt < Self.blindGrace { return false }
        deafLogged = false
        return true
    }

    private func recoverDeafTap(reason: String) {
        if !deafLogged {
            Log.input.error("event tap is deaf (\(reason, privacy: .public)); guard fails open until it hears input again")
            deafLogged = true
        }
        let t = now()
        lastBlindAt = t
        guard t - lastDeafRestart > 5 else { return }
        lastDeafRestart = t
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.stop()
            if self.start() { Log.input.notice("event tap rebuilt after going deaf") }
        }
    }

    func timeSinceNavigation(at t: TimeInterval = now()) -> TimeInterval { lastNavigation.map { t - $0.time } ?? .infinity }
    func timeSinceLaunchIntent(at t: TimeInterval = now()) -> TimeInterval { lastLaunchIntent.map { t - $0.time } ?? .infinity }
    func timeSinceGlobalHotkey(at t: TimeInterval = now()) -> TimeInterval { t - lastGlobalHotkeyTime }
    func timeSinceAny(at t: TimeInterval = now()) -> TimeInterval { lastAny.map { t - $0.time } ?? .infinity }
    func timeSinceClick(at t: TimeInterval = now()) -> TimeInterval { t - lastClickTime }
    func timeSinceLeftClick(at t: TimeInterval = now()) -> TimeInterval { t - lastLeftClickTime }

    /// A left click (⌘-click included) or Return within `window`: the gestures that open links.
    /// Browsers can take a few seconds to come forward after a link is opened in another app.
    func didOpenLinkGesture(within window: TimeInterval = 3.0, at t: TimeInterval = now()) -> Bool {
        t - lastLeftClickTime < window || t - lastReturnKeyTime < window
    }
    func didClickNotificationZone(within window: TimeInterval = 2.8, at t: TimeInterval = now()) -> Bool {
        t - lastNotificationZoneClickTime < window
    }

    /// Returns true if the user recently clicked directly on a normal window owned by `pid`
    /// (resolved asynchronously on `windowLookupQueue`, never blocking the main thread) or clicked the menu bar.
    func didUserClickWindow(of pid: pid_t, within window: TimeInterval = 0.8, at t: TimeInterval = now()) -> Bool {
        guard t - lastClickTime < window else { return false }
        if lastClickPID == pid { return true }
        guard let loc = lastClickLocation else { return false }
        return Self.isMenuBarPoint(loc)
    }

    /// Returns false when the tap cannot be created (missing Input Monitoring / Accessibility).
    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        var mask: CGEventMask = 0
        for t: CGEventType in [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel] {
            mask |= CGEventMask(1) << CGEventMask(t.rawValue)
        }
        for raw in Self.gestureTypes { mask |= CGEventMask(1) << CGEventMask(raw) }

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .listenOnly, eventsOfInterest: mask,
                                          callback: inputTapCallback, userInfo: refcon) else {
            Log.input.error("CGEventTap creation failed — Input Monitoring/Accessibility not granted?")
            return false
        }
        self.tap = tap
        shared.setTap(tap)
        tapInstalledAt = now()
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        Self.tapThread.add(runLoopSource)
        CGEvent.tapEnable(tap: tap, enable: true)
        Log.input.info("event tap installed; desktop shortcuts enabled: \(self.hotKeys.enabledDesktopShortcutCount, privacy: .public)")
        // Check every 2 s, so a deaf tap is rebuilt right away instead of only when a decision is needed.
        if healthTimer == nil {
            let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
                guard let self, self.tap != nil else { return }
                _ = self.isHealthy
            }
            timer.tolerance = 0.5
            RunLoop.main.add(timer, forMode: .common)
            healthTimer = timer
        }
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let src = runLoopSource { Self.tapThread.remove(src) }
        shared.setTap(nil)
        tap = nil; runLoopSource = nil
    }

    /// Runs on the tap thread. Must return at once: stamp the event, copy it, hand it to the main thread.
    fileprivate func receive(type: CGEventType, event: CGEvent) {
        let t = now()
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // Switch it back on right here, without waiting for the main thread.
            shared.reenableTap()
            DispatchQueue.main.async { [weak self] in self?.tapWasDisabled(type, at: t) }
            return
        }
        shared.noteHeard(at: t)
        guard let copy = event.copy() else { return }
        DispatchQueue.main.async { [weak self] in self?.handle(type: type, event: copy, at: t) }
    }

    private func tapWasDisabled(_ type: CGEventType, at t: TimeInterval) {
        let why = type == .tapDisabledByTimeout ? "timeout" : "user input / secure input"
        Log.input.notice("event tap disabled by system (\(why, privacy: .public)); re-enabled")
        // Secure input switches the tap off this way. The 2 s health tick can miss a short secure
        // session (a quick sudo prompt), so start the keystroke-exclusion window here too.
        if type == .tapDisabledByUserInput { lastSecureInput = t }
        // A timeout means events were dropped while the tap was off.
        if type == .tapDisabledByTimeout { lastBlindAt = t }
    }

    /// Main thread. `t` is when the event reached the tap, which can be earlier than now if the main
    /// thread was busy.
    private func handle(type: CGEventType, event: CGEvent, at t: TimeInterval) {
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticMarker {
            // Kalmor's own keys (a switch-back, a paste) move the system's input counters too. They are not
            // user input, but hearing them proves the tap works, so the deaf check must count them.
            if expectedSyntheticDockSwipes > 0, Self.gestureTypes.contains(type.rawValue),
               let field = Self.gestureHIDTypeField, event.getIntegerValueField(field) == Self.hidDockSwipe {
                expectedSyntheticDockSwipes -= 1
            }
            lastSyntheticHeard = t
            return
        }

        switch type {
        case .keyDown:
            classifyKey(event, at: t)
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            let point = event.location
            lastClickLocation = point
            lastClickTime = t
            if type == .leftMouseDown {
                lastLeftClickTime = t
                if Self.isNotificationBannerPoint(point) {
                    lastNotificationZoneClickTime = t
                }
            }
            lastClickPID = nil
            if Self.isMenuBarPoint(point) {
                record(.systemUIClick, t, "menu bar")
            } else {
                record(.click, t, "", log: false)
            }
            // Never call CGWindowListCopyWindowInfo synchronously inside CGEventTap (causes tapDisabledByTimeout).
            windowLookupQueue.async { [weak self] in
                let sysOwner = Self.systemUIOwner(at: point)
                let normalInfo = Self.normalWindowOwnerInfo(at: point)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if let normalInfo, self.lastClickTime == t {
                        self.lastClickPID = normalInfo.pid
                        if sysOwner == nil, self.lastNotificationZoneClickTime == t {
                            // The click landed on a normal app window (e.g. top-right of Chrome), not a banner.
                            self.lastNotificationZoneClickTime = -.infinity
                        }
                        if normalInfo.owner == "Finder" {
                            self.lastFinderWindowClickTime = t
                            if t - self.lastFinderClickTime < 0.55 {
                                self.record(.finderOpen, t, "Finder double-click")
                                self.lastFinderClickTime = -.infinity
                            } else {
                                self.lastFinderClickTime = t
                            }
                        }
                    }
                    if let sysOwner {
                        if sysOwner.contains("Notification") {
                            self.lastNotificationZoneClickTime = t
                        }
                        self.record(.systemUIClick, t, sysOwner)
                    }
                }
            }
        case .scrollWheel:
            record(.scroll, t, "", log: false)
        default:
            classifyGesture(type: type, event: event, at: t)
        }
    }

    private func classifyKey(_ event: CGEvent, at t: TimeInterval) {
        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        let core = flags.intersection(SymbolicHotKeys.coreMask)
        if keyCode == 36 || keyCode == 76 { lastReturnKeyTime = t }

        // Window close / hide / quit / minimize: macOS intentionally focuses the window underneath.
        let isDismissKey = core == .maskCommand && (keyCode == 13 || keyCode == 4 || keyCode == 12 || keyCode == 46) // W, H, Q, M
        // Common launchers: Apple Spotlight, or ⌘Space / ⌥Space / ⌃Space (Raycast, Alfred, etc.)
        let isLauncherKey = hotKeys.matches(SymbolicHotKeys.spotlight, keyCode: keyCode, flags: flags)
            || (keyCode == 49 && (core == .maskCommand || core == .maskAlternate || core == .maskControl))
        // Non-editing global hotkey (⌃ or ⌥ modifier combos, e.g. iTerm2 hotkey window, Raycast, F-keys)
        let isGlobalAppHotkey = core.contains(.maskControl) || core.contains(.maskAlternate)

        if let id = hotKeys.matchesNavigation(keyCode: keyCode, flags: flags) {
            record(.spaceShortcut, t, "symbolic hotkey #\(id)")
        } else if keyCode == 160 || keyCode == 131 { // Mission Control / Launchpad hardware keys
            record(.missionControlKey, t, "key \(keyCode)")
        } else if core.contains(.maskCommand) && (keyCode == 48 || keyCode == 50) { // ⌘Tab, ⌘`
            record(.appSwitcher, t, keyCode == 48 ? "⌘Tab" : "⌘`")
        } else if isDismissKey {
            record(.windowDismiss, t, "⌘W/H/Q/M")
        } else if isLauncherKey {
            lastLauncherHotkey = t
            lastGlobalHotkeyTime = t
            record(.globalHotkey, t, "launcher hotkey")
        } else if (keyCode == 36 || keyCode == 76), t - lastLauncherHotkey < 8 { // Return / Enter in launcher
            lastLauncherHotkey = -.infinity
            record(.launcherConfirm, t, "return after launcher")
        } else if isGlobalAppHotkey {
            lastGlobalHotkeyTime = t
            record(.globalHotkey, t, "hotkey \(keyCode)", log: false)
        } else {
            record(.key, t, "", log: false)
        }
    }

    private func classifyGesture(type: CGEventType, event: CGEvent, at t: TimeInterval) {
        guard let field = Self.gestureHIDTypeField else { return }
        let hid = event.getIntegerValueField(field)
        if hid == Self.hidDockSwipe {
            // Drop Kalmor's own synthetic DockSwipe events on macOS 27 (they re-enter with sourcePid == 0
            // and without userData, within milliseconds of posting).
            if expectedSyntheticDockSwipes > 0 {
                if t <= syntheticDockSwipeExpires {
                    if event.getIntegerValueField(.eventSourceUnixProcessID) == 0 {
                        expectedSyntheticDockSwipes -= 1
                        lastSyntheticHeard = t
                        return
                    }
                } else {
                    expectedSyntheticDockSwipes = 0
                }
            }
            let raw = Self.gesturePhaseField.map { event.getIntegerValueField($0) } ?? 0
            // The phase field is undocumented and has moved between macOS versions. Use it only once this
            // run has shown a sane "began, then changed" sequence; until then the tracker infers the end
            // of a swipe from the events stopping.
            if raw == SwipeTracker.Phase.began { swipeSawBegan = true }
            else if raw == SwipeTracker.Phase.changed, swipeSawBegan { swipePhasesTrusted = true }
            let phase: Int64 = swipePhasesTrusted && [1, 2, 4, 8].contains(raw) ? raw : 0
            swipes.event(phase: phase, at: t)
            if raw != SwipeTracker.Phase.changed, raw != lastSwipePhaseLogged || t - lastGestureLog > 2 {
                lastSwipePhaseLogged = raw; lastGestureLog = t
                let progress = Self.gestureProgressField.map { event.getDoubleValueField($0) } ?? 0
                Log.input.debug("dock swipe phase=\(raw) trusted=\(self.swipePhasesTrusted) progress=\(progress, format: .fixed(precision: 3))")
            }
            if phase != SwipeTracker.Phase.cancelled {
                record(.trackpadSwipe, t, "dock swipe", log: false)
            }
        } else if t - lastGestureLog > 2 {
            lastGestureLog = t // rate-limited calibration log
            Log.input.debug("gesture event type=\(type.rawValue) hidType=\(hid) (not a Space swipe)")
        }
    }

    private func record(_ kind: InputKind, _ t: TimeInterval, _ detail: String, log: Bool = true) {
        let stamp = InputStamp(kind: kind, time: t, detail: detail)
        lastAny = stamp
        if kind.isLaunchIntent {
            lastLaunchIntent = stamp
        }
        if kind.isNavigation {
            lastNavigation = stamp
            Log.input.debug("navigation input: \(kind.rawValue, privacy: .public) \(detail, privacy: .public)")
        } else if log {
            Log.input.debug("input: \(kind.rawValue, privacy: .public) \(detail, privacy: .public)")
        }
    }

    /// True if `point` (in CGEvent global coordinates, top-left origin) lies inside the top menu bar.
    static func isMenuBarPoint(_ point: CGPoint) -> Bool {
        point.y >= 0 && point.y <= 38
    }

    /// True if `point` (in CGEvent global coordinates, top-left origin) lies inside the top-right
    /// macOS Notification Center banner area of the display containing `point`.
    static func isNotificationBannerPoint(_ point: CGPoint) -> Bool {
        var displayCount: UInt32 = 0
        var displayID: CGDirectDisplayID = 0
        if CGGetDisplaysWithPoint(point, 1, &displayID, &displayCount) == .success, displayCount > 0 {
            let bounds = CGDisplayBounds(displayID)
            return point.x >= bounds.maxX - 420 && point.y >= bounds.minY && point.y <= bounds.minY + 260
        }
        let mainBounds = CGDisplayBounds(CGMainDisplayID())
        return point.x >= mainBounds.maxX - 420 && point.y >= mainBounds.minY && point.y <= mainBounds.minY + 260
    }

    /// True if `point` lies anywhere along the right-hand Notification Center & Widgets sidebar.
    static func isRightSidebarPoint(_ point: CGPoint) -> Bool {
        var displayCount: UInt32 = 0
        var displayID: CGDirectDisplayID = 0
        if CGGetDisplaysWithPoint(point, 1, &displayID, &displayCount) == .success, displayCount > 0 {
            let bounds = CGDisplayBounds(displayID)
            return point.x >= bounds.maxX - 420
        }
        let mainBounds = CGDisplayBounds(CGMainDisplayID())
        return point.x >= mainBounds.maxX - 420
    }

    /// System UI owner (Dock, Mission Control, Notification Center, Spotlight, Menu Bar) at `point`, if any.
    static func systemUIOwner(at point: CGPoint) -> String? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for w in list {
            guard let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  let rect = CGRect(dictionaryRepresentation: b as CFDictionary),
                  rect.contains(point) else { continue }
            if let alpha = w[kCGWindowAlpha as String] as? Double, alpha <= 0 { continue }
            let owner = w[kCGWindowOwnerName as String] as? String ?? ""
            if owner == "Window Server" { continue }
            if Self.systemUIOwners.contains(owner) { return owner }
            let layer = (w[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            if layer == 0 { return nil } // hit a normal app window first
        }
        return nil
    }

    /// Top-most normal (`layer == 0`) app window under `point`, ignoring transparent/pass-through overlays.
    static func normalWindowOwnerInfo(at point: CGPoint) -> (owner: String, pid: pid_t)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for w in list {
            let layer = (w[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            if layer != 0 { continue }
            guard let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  let rect = CGRect(dictionaryRepresentation: b as CFDictionary),
                  rect.contains(point) else { continue }
            if let alpha = w[kCGWindowAlpha as String] as? Double, alpha <= 0 { continue }
            let owner = w[kCGWindowOwnerName as String] as? String ?? ""
            if owner == "Window Server" { continue }
            let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            return (owner, pid)
        }
        return nil
    }

    /// Returns true if the top-most normal (`layer == 0`) window at `point` belongs to `pid`.
    static func normalWindowBelongs(to pid: pid_t, at point: CGPoint) -> Bool {
        normalWindowOwnerInfo(at: point)?.pid == pid
    }
}

private func inputTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                              refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if let refcon {
        Unmanaged<UserInputMonitor>.fromOpaque(refcon).takeUnretainedValue().receive(type: type, event: event)
    }
    return Unmanaged.passUnretained(event)
}

/// State shared between the tap thread and the main thread, behind one lock.
private final class SharedTapState: @unchecked Sendable {
    private var lock = os_unfair_lock()
    private var tap: CFMachPort?
    private var heard: TimeInterval = -.infinity

    func setTap(_ tap: CFMachPort?) { os_unfair_lock_lock(&lock); self.tap = tap; os_unfair_lock_unlock(&lock) }
    func reenableTap() {
        os_unfair_lock_lock(&lock); let t = tap; os_unfair_lock_unlock(&lock)
        if let t { CGEvent.tapEnable(tap: t, enable: true) }
    }
    /// When the tap last received any event (the user's or Kalmor's own).
    func noteHeard(at t: TimeInterval) { os_unfair_lock_lock(&lock); heard = t; os_unfair_lock_unlock(&lock) }
    var lastHeard: TimeInterval { os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }; return heard }
}

/// A thread that does nothing but service event-tap sources.
private final class TapThread {
    private var runLoop: CFRunLoop?
    private let ready = DispatchSemaphore(value: 0)

    init() {
        let thread = Thread { [weak self] in
            self?.runLoop = CFRunLoopGetCurrent()
            // A run loop with no sources returns at once; a far-future timer keeps it alive.
            let keepAlive = CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + 1e10, 1e10, 0, 0) { _ in }
            CFRunLoopAddTimer(CFRunLoopGetCurrent(), keepAlive, .commonModes)
            self?.ready.signal()
            CFRunLoopRun()
        }
        thread.name = "dev.kalmor.input-tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
    }

    func add(_ source: CFRunLoopSource?) {
        guard let runLoop, let source else { return }
        CFRunLoopAddSource(runLoop, source, .commonModes)
        CFRunLoopWakeUp(runLoop)
    }

    func remove(_ source: CFRunLoopSource) {
        guard let runLoop else { return }
        CFRunLoopRemoveSource(runLoop, source, .commonModes)
    }
}
