import AppKit
import ApplicationServices

/// Strategy B — prevention: when an app creates a window on a Space other than the one you are on,
/// try to move that window to your current Space BEFORE macOS follows it.
///
/// The Accessibility API can detect new windows (kAXWindowCreatedNotification) but has no notion of
/// Spaces, so the actual move uses CGSMoveWindowsToManagedSpace. Since macOS 14.5 the WindowServer
/// ignores that call for windows owned by OTHER processes (yabai needs Dock injection + SIP off for it).
/// We therefore verify every attempt and switch the strategy off automatically when it never works,
/// leaving switch-back (strategy A) as the reliable path.
final class WindowPullManager {
    struct Stats { var attempts = 0; var successes = 0; var failures = 0 }

    /// Supplies (current snapshot, is the user navigating right now?, is this app protected?).
    var currentSnapshot: () -> SpacesSnapshot? = { nil }
    var userIsNavigating: () -> Bool = { false }
    var isProtected: (String?) -> Bool = { _ in true }
    var isEnabled: () -> Bool = { true }

    private(set) var stats = Stats()
    private(set) var autoDisabled = false
    /// Time of the last successful pull, so the decision engine can log it.
    private(set) var lastPull: (pid: pid_t, time: TimeInterval)?

    private var observers: [pid_t: AXObserver] = [:]
    private var wsObservers: [NSObjectProtocol] = []
    private let cgs = CGSPrivate.shared

    var statusText: String {
        if autoDisabled { return "Pull new windows: unsupported on this macOS (0/\(stats.attempts) worked)" }
        return "Pull new windows: \(stats.successes)/\(stats.attempts) worked"
    }

    func start() {
        guard AXIsProcessTrusted() else { Log.prevention.info("not starting: no Accessibility permission"); return }
        NSWorkspace.shared.runningApplications.forEach { observe($0) }
        let nc = NSWorkspace.shared.notificationCenter
        wsObservers.append(nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            if let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { self?.observe(app) }
        })
        wsObservers.append(nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            if let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { self?.unobserve(app.processIdentifier) }
        })
        Log.prevention.info("observing \(self.observers.count) apps for new windows")
    }

    func stop() {
        wsObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        wsObservers.removeAll()
        Array(observers.keys).forEach(unobserve)
    }

    private func observe(_ app: NSRunningApplication, isRetry: Bool = false) {
        let pid = app.processIdentifier
        guard app.activationPolicy == .regular, pid != getpid(), observers[pid] == nil else { return }
        var observer: AXObserver?
        guard AXObserverCreate(pid, axWindowCreatedCallback, &observer) == .success, let observer else { return }
        let appElement = AXUIElementCreateApplication(pid)
        // An app that is still launching may not answer; never hold the main thread for it.
        AXUIElementSetMessagingTimeout(appElement, 0.25)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let err = AXObserverAddNotification(observer, appElement, kAXWindowCreatedNotification as CFString, refcon)
        guard err == .success else {
            if err == .cannotComplete, !isRetry {
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self, weak app] in
                    if let self, let app, !app.isTerminated { self.observe(app, isRetry: true) }
                }
            }
            Log.prevention.debug("cannot observe \(app.localizedName ?? "?", privacy: .public): AXError \(err.rawValue)")
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        observers[pid] = observer
    }

    private func unobserve(_ pid: pid_t) {
        guard let obs = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
    }

    fileprivate func windowCreated(_ element: AXUIElement) {
        guard isEnabled(), !autoDisabled else { return }
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        let app = NSRunningApplication(processIdentifier: pid)
        guard isProtected(app?.bundleIdentifier), !userIsNavigating() else { return }

        // Only real document windows — skip sheets, dialogs, popovers, tooltips.
        var subrole: CFTypeRef?
        AXUIElementSetMessagingTimeout(element, 0.25)
        AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        guard (subrole as? String) == (kAXStandardWindowSubrole as String) else { return }

        guard let wid = cgs.windowID(of: element), let snap = currentSnapshot() else { return }
        let windowSpaces = cgs.spaces(forWindow: wid)
        // Destination: the current Space of the focused display.
        guard let target = snap.activeSpaceID ?? snap.displays.first?.currentSpaceID,
              let targetInfo = snap.space(target), targetInfo.kind == .desktop else { return }
        guard !windowSpaces.isEmpty, !windowSpaces.contains(target) else { return } // already here

        let name = app?.localizedName ?? "pid \(pid)"
        Log.prevention.info("new window \(wid) of \(name, privacy: .public) on \(windowSpaces, privacy: .public); pulling to \(target)")
        stats.attempts += 1
        cgs.moveWindows([wid], toSpace: target)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            if self.cgs.spaces(forWindow: wid).contains(target) {
                self.stats.successes += 1
                self.lastPull = (pid, now())
                Log.prevention.info("pull OK for window \(wid)")
            } else {
                self.stats.failures += 1
                Log.prevention.info("pull IGNORED by WindowServer for window \(wid)")
                if self.stats.successes == 0 && self.stats.failures >= 3 {
                    self.autoDisabled = true
                    Log.prevention.notice("disabling window pull: never succeeded on this macOS; relying on switch-back")
                }
            }
        }
    }
}

private func axWindowCreatedCallback(observer: AXObserver, element: AXUIElement,
                                     notification: CFString, refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    Unmanaged<WindowPullManager>.fromOpaque(refcon).takeUnretainedValue().windowCreated(element)
}
