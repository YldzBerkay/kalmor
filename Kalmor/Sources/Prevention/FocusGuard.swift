import AppKit
import ApplicationServices
import Darwin

/// Preemptive focus & auto-launch guard.
///
/// Reacts at T = 0 ms to `willLaunchApplicationNotification`, `didLaunchApplicationNotification`,
/// and `didActivateApplicationNotification` BEFORE WindowServer commits a Space slide (which
/// happens ~450 ms after activation) AND blocks same-Space focus stealing from new windows/tabs.
///
/// Distinguishes user-opened apps from automatically-opened ones using:
/// 1. Process lineage (`ppid` via `proc_pidinfo`): user launches via Dock/Finder/Spotlight/Raycast
///    are spawned by `launchd` (`ppid == 1`); automated scripts/tests (like `godot`) have a
///    non-`launchd` parent process or no bundle ID.
/// 2. User launch intent (Dock/Menu Bar click, Finder double-click, Spotlight/Raycast/Alfred Return)
///    within 4 s, plus direct window clicks and global app hotkeys.
final class FocusGuard {
    struct Stats {
        var blockedFocus = 0
        var hiddenLaunches = 0
    }

    /// Callbacks supplied by ProtectionController.
    var isFocusBlockingEnabled: () -> Bool = { true }
    var isHideAutoLaunchedEnabled: () -> Bool = { true }
    var isLogOnly: () -> Bool = { false }
    var isInputMonitorRunning: () -> Bool = { true }
    var isUserNavigation: () -> Bool = { false }
    var isUserLaunchIntent: () -> Bool = { false }
    var isRecentGlobalHotkey: () -> Bool = { false }
    var isRecentLeftClick: () -> Bool = { false }
    /// Click or Return in the last few seconds (a link may have been opened).
    var didOpenLinkGesture: () -> Bool = { false }
    var didClickNotificationBanner: () -> Bool = { false }
    var didUserClickApp: (pid_t) -> Bool = { _ in false }
    var isProtected: (String?) -> Bool = { _ in true }
    var onEvent: ((_ verdict: DecisionEvent.Verdict, _ reason: String, _ app: NSRunningApplication) -> Void)?

    private(set) var stats = Stats()
    /// The last intentionally focused regular app.
    private(set) var anchorApp: NSRunningApplication? {
        didSet {
            guard oldValue?.processIdentifier != anchorApp?.processIdentifier else { return }
            anchorHistory.append((oldValue, now()))
            if anchorHistory.count > 16 { anchorHistory.removeFirst(anchorHistory.count - 16) }
        }
    }
    /// Previous anchors and when they were replaced, so a Space revert can find who had focus before the jump.
    private var anchorHistory: [(app: NSRunningApplication?, replacedAt: TimeInterval)] = []
    /// While Kalmor walks back to the previous Space, apps on the Spaces it passes activate; those are ours.
    private var spaceRevertUntil: TimeInterval = 0
    private var revertAnchor: NSRunningApplication?

    /// PIDs launched recently — used to detect background/automated launches (e.g. godot, scripts).
    private var recentLaunches: [pid_t: TimeInterval] = [:]
    /// PIDs confirmed as launched by the user (Dock, Finder, Spotlight/Raycast/Alfred).
    private var userLaunchedPIDs: Set<pid_t> = []
    /// Per-key timestamps of focus-block actions to prevent tug-of-war loops.
    private var blockHistory: [String: [TimeInterval]] = [:]
    private var backoffUntil: [String: TimeInterval] = [:]
    /// Ignore didActivate for our own anchor reclaim briefly.
    private var reclaimingUntil: TimeInterval = 0
    /// When Kalmor last blocked an app from taking focus (a focus steal or an auto-launched app).
    private(set) var lastBlockAt: TimeInterval = 0
    private var observers: [NSObjectProtocol] = []

    var statusText: String {
        "Focus guard: \(stats.blockedFocus) focus blocked, \(stats.hiddenLaunches) auto-launches hidden"
    }

    func start() {
        stop()
        if let front = NSWorkspace.shared.frontmostApplication,
           front.activationPolicy == .regular,
           front.processIdentifier != getpid() {
            anchorApp = front
        }

        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSWorkspace.willLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.handleLaunch(app, phase: "willLaunch")
        })
        observers.append(nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.handleLaunch(app, phase: "didLaunch")
        })
        observers.append(nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.handleActivate(app)
        })
        observers.append(nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.recentLaunches.removeValue(forKey: app.processIdentifier)
            self?.userLaunchedPIDs.remove(app.processIdentifier)
            if self?.anchorApp?.processIdentifier == app.processIdentifier {
                self?.anchorApp = nil
            }
        })
        Log.prevention.info("FocusGuard started (anchor=\(self.anchorApp?.localizedName ?? "-", privacy: .public))")
    }

    func stop() {
        let nc = NSWorkspace.shared.notificationCenter
        observers.forEach { nc.removeObserver($0) }
        observers.removeAll()
    }

    /// Sync anchor to whatever is frontmost (called after intentional Space navigation).
    func syncAnchorToFrontmost() {
        if let front = NSWorkspace.shared.frontmostApplication,
           front.activationPolicy == .regular,
           front.processIdentifier != getpid() {
            anchorApp = front
        }
    }

    /// Kalmor is about to switch back to the Space the user was on. The app that jumped in may already be
    /// the anchor; put back the app that had focus before `jumpAt`, and stand aside while the switch runs so
    /// apps on the Spaces it passes (and on the target) are not treated as focus steals.
    func beginSpaceRevert(jumpAt: TimeInterval, timeout: TimeInterval) {
        if let entry = anchorHistory.first(where: { $0.replacedAt > jumpAt }),
           let before = entry.app, !before.isTerminated {
            anchorApp = before
        }
        revertAnchor = anchorApp
        spaceRevertUntil = now() + timeout
    }

    /// The app that had focus before `jumpAt` (what `beginSpaceRevert` will put back), without changing anything.
    func appBeforeJump(at jumpAt: TimeInterval) -> NSRunningApplication? {
        let app = anchorHistory.first(where: { $0.replacedAt > jumpAt })?.app ?? anchorApp
        guard let app, !app.isTerminated, app.processIdentifier != getpid() else { return nil }
        return app
    }

    /// The switch back finished. On success, give focus back to the app the user was using before the jump.
    func endSpaceRevert(succeeded: Bool) {
        spaceRevertUntil = 0
        defer { revertAnchor = nil }
        guard succeeded, let anchor = revertAnchor, !anchor.isTerminated else {
            syncAnchorToFrontmost()
            return
        }
        anchorApp = anchor
        reclaimFocus(to: anchor)
    }

    // MARK: - Launch handling

    private func handleLaunch(_ app: NSRunningApplication, phase: String) {
        let pid = app.processIdentifier
        guard app.activationPolicy == .regular, pid != getpid() else { return }
        let t = now()
        recentLaunches[pid] = t
        if recentLaunches.count > 64 {
            recentLaunches = recentLaunches.filter { t - $0.value < 30 }
        }

        let ppid = Self.parentPID(of: pid)
        let launchedByLaunchd = (ppid == 1)
        // A click just before a launchd-spawned launch counts too (a file opened from a Finder window, an
        // Open-With menu, a notification): activation already accepts it, and without it Kalmor pulled
        // focus back to the previous app while the new one was opening, leaving its window behind.
        let userIntent = isUserLaunchIntent() || isUserNavigation() || didUserClickApp(pid)
            || (launchedByLaunchd && (isRecentLeftClick() || didClickNotificationBanner()))

        // If the user explicitly triggered a launch (Dock, Finder double-click, Spotlight/Raycast/Alfred, Menu Bar)
        // AND LaunchServices spawned it (ppid == 1), remember this PID as user-launched so it won't be blocked
        // even if it takes several seconds to finish booting and activate.
        if launchedByLaunchd && userIntent {
            userLaunchedPIDs.insert(pid)
            Log.prevention.notice("FocusGuard marked \(app.localizedName ?? "?", privacy: .public) (pid \(pid), ppid 1) as user-launched")
            return
        }
        if userLaunchedPIDs.contains(pid) { return }

        guard isHideAutoLaunchedEnabled(), isInputMonitorRunning() else { return }
        guard isProtected(app.bundleIdentifier) else { return }
        guard let anchor = anchorApp, !anchor.isTerminated, anchor.processIdentifier != pid else { return }

        let name = app.localizedName ?? "pid \(pid)"
        let origin = launchedByLaunchd ? "background launchd" : "spawned by ppid \(ppid)"
        if isLogOnly() {
            Log.prevention.notice("FocusGuard [log-only] would hide auto-launched \(name, privacy: .public) (\(phase, privacy: .public), \(origin, privacy: .public))")
            return
        }

        // Hide the newly auto-launched app before it can pull the Space or steal focus.
        let hid = app.hide()
        reclaimFocus(to: anchor)
        lastBlockAt = now()
        // An app that is still launching often ignores hide() and then opens its first window on another
        // Space, which slides you there (seen with Word and Pages). Keep re-hiding it for its first seconds.
        if !hid { scheduleHideRetries(for: app) }
        if phase != "didLaunch" && !hid {
            Log.prevention.notice("FocusGuard kept \(anchor.localizedName ?? "?", privacy: .public) in front while \(name, privacy: .public) launches (\(phase, privacy: .public), \(origin, privacy: .public))")
        }
        if phase == "didLaunch" || hid {
            stats.hiddenLaunches += 1
            Log.prevention.notice("FocusGuard hid auto-launched \(name, privacy: .public) (\(phase, privacy: .public), \(origin, privacy: .public), hid=\(hid, privacy: .public)) → kept \(anchor.localizedName ?? "?", privacy: .public)")
            onEvent?(.reverted, "hid auto-launched app (\(origin))", app)
        }
    }

    // MARK: - Activation handling

    private func handleActivate(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard app.activationPolicy == .regular, pid != getpid() else { return }
        let t = now()

        // If this is our own reclaim bringing back the anchor app, accept it silently.
        if t < reclaimingUntil, anchorApp?.processIdentifier == pid {
            return
        }
        // Kalmor is switching back to the previous Space: these activations come from that switch.
        if t < spaceRevertUntil {
            return
        }

        // Intentional activation checks: if any passes, this app becomes the new anchor.
        if !isFocusBlockingEnabled() || !isInputMonitorRunning() {
            anchorApp = app
            return
        }
        if !isProtected(app.bundleIdentifier) {
            anchorApp = app
            return
        }
        let wasJustLaunched = recentLaunches[pid].map { t - $0 < 6.0 } ?? false
        if userLaunchedPIDs.contains(pid) {
            // User opened this app themselves; allow it to take focus and consume the one-time boot pass
            // once it has activated.
            userLaunchedPIDs.remove(pid)
            anchorApp = app
            return
        }
        // Check if this activation came from a user action:
        // - explicit navigation (⌘Tab, ⌃←/→, swipe, Dock/Menu Bar click, Spotlight/Raycast Return, ⌘W/H/Q/M)
        // - clicking a macOS Notification banner (top-right notification area)
        // - clicking a link/button inside the current app that activates an already-running app or launchd app
        // - clicking directly on a window of this app (overlay-proof)
        // - pressing a global app hotkey (e.g. iTerm2 hotkey window) for an already-running app
        let ppid = Self.parentPID(of: pid)
        let userTriggeredLaunch = wasJustLaunched && ppid == 1 && (isUserLaunchIntent() || isRecentLeftClick() || didClickNotificationBanner())
        // A browser coming forward shortly after a click / Return is almost always a link the user opened
        // in another app (chat, terminal, editor). Browsers can take 1-3 s to activate, longer than a plain click.
        let userOpenedLink = BrowserApps.isBrowser(app.bundleIdentifier) && didOpenLinkGesture()
            && (!wasJustLaunched || ppid == 1)
        let userTriggeredSwitch = userOpenedLink
            || isUserNavigation()
            || didClickNotificationBanner()
            || didUserClickApp(pid)
            || (!wasJustLaunched && (isRecentLeftClick() || isRecentGlobalHotkey()))
        if userTriggeredLaunch || userTriggeredSwitch {
            anchorApp = app
            return
        }
        guard let anchor = anchorApp, !anchor.isTerminated else {
            anchorApp = app
            return
        }
        if anchor.processIdentifier == pid {
            return
        }

        // Unwanted automatic focus steal!
        let key = app.bundleIdentifier ?? app.localizedName ?? "pid-\(pid)"
        if let until = backoffUntil[key], t < until {
            Log.prevention.debug("FocusGuard backing off from \(key, privacy: .public)")
            return
        }

        let name = app.localizedName ?? "pid \(pid)"
        let anchorName = anchor.localizedName ?? "pid \(anchor.processIdentifier)"

        if isLogOnly() {
            Log.prevention.notice("FocusGuard [log-only] would block focus steal by \(name, privacy: .public) (launched=\(wasJustLaunched), ppid=\(ppid), keeping \(anchorName, privacy: .public))")
            onEvent?(.wouldRevert, "automatic focus steal (launched=\(wasJustLaunched), ppid=\(ppid))", app)
            return
        }

        noteBlock(for: key, at: t)
        lastBlockAt = t

        // If this app just auto-launched (e.g. godot / script / popup), hide it to prevent Space slide.
        if wasJustLaunched && isHideAutoLaunchedEnabled() {
            _ = app.hide()
            stats.hiddenLaunches += 1
        }

        reclaimFocus(to: anchor)
        stats.blockedFocus += 1
        Log.prevention.notice("FocusGuard blocked focus steal by \(name, privacy: .public) (justLaunched=\(wasJustLaunched, privacy: .public), ppid=\(ppid)) → restored \(anchorName, privacy: .public)")
        onEvent?(.reverted, wasJustLaunched ? "blocked auto-launch focus (ppid \(ppid))" : "blocked automatic focus steal", app)

        // Some apps (Electron, Godot, browsers) call activate twice during startup/tab open.
        // Reinforce once after 60 ms if the offending app grabbed frontmost again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self, weak app, weak anchor] in
            guard let self, let app, let anchor, !anchor.isTerminated, !app.isTerminated else { return }
            guard !self.isUserNavigation(), !self.didUserClickApp(app.processIdentifier) else { return }
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier {
                if wasJustLaunched && self.isHideAutoLaunchedEnabled() { _ = app.hide() }
                self.reclaimFocus(to: anchor)
            }
        }
    }

    private func scheduleHideRetries(for app: NSRunningApplication) {
        let pid = app.processIdentifier
        for delay in [0.1, 0.25, 0.5, 0.8, 1.2, 1.8, 2.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak app] in
                guard let self, let app, !app.isTerminated, !app.isHidden else { return }
                // Stop as soon as the user takes this app on purpose.
                guard !self.userLaunchedPIDs.contains(pid), self.anchorApp?.processIdentifier != pid,
                      !self.isUserNavigation(), !self.didUserClickApp(pid) else { return }
                if app.hide() {
                    Log.prevention.notice("FocusGuard hid \(app.localizedName ?? "pid \(pid)", privacy: .public) on retry after \(delay, privacy: .public)s")
                }
            }
        }
    }

    /// Parent PID via Darwin's `proc_pidinfo(PROC_PIDTBSDINFO)`. Returns 1 for `launchd`-spawned apps.
    private static func parentPID(of pid: pid_t) -> pid_t {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let res = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        return res == size ? pid_t(info.pbi_ppid) : 0
    }

    private func reclaimFocus(to anchor: NSRunningApplication) {
        reclaimingUntil = now() + 0.35
        anchor.activate(options: [.activateIgnoringOtherApps])
        guard AXIsProcessTrusted() else { return }
        // Off the main thread: a busy app (one still launching, a game compiling shaders) can take the
        // full accessibility timeout to answer, and a blocked main thread makes macOS switch off the
        // input monitor, after which the guard can no longer tell the user's swipes from an app's.
        let pid = anchor.processIdentifier
        Self.axQueue.async {
            let axApp = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(axApp, 0.5)
            AXUIElementSetAttributeValue(axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
    }

    private static let axQueue = DispatchQueue(label: "dev.kalmor.focusguard.ax", qos: .userInteractive)

    /// 5 focus-blocks for the same app within 4 s → back off for 8 s to avoid tug-of-war.
    private func noteBlock(for key: String, at t: TimeInterval) {
        var h = (blockHistory[key] ?? []).filter { t - $0 < 4 }
        h.append(t)
        blockHistory[key] = h
        if h.count >= 5 {
            backoffUntil[key] = t + 8
            blockHistory[key] = []
            Log.prevention.notice("FocusGuard tug-of-war with \(key, privacy: .public): backing off for 8s")
        }
    }
}
