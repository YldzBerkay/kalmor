import AppKit
import ApplicationServices

/// Windows-style Auto-Quit: when an application's last standard window is closed,
/// gracefully terminates (`app.terminate()`) the application instead of leaving it idle in the background.
final class AutoQuitManager {
    private let settings: Settings
    private var observers: [pid_t: AXObserver] = [:]
    private var wsObservers: [NSObjectProtocol] = []
    private(set) var quitCount = 0

    /// System apps that should never be auto-quit when their last window closes.
    private static let alwaysExcluded: Set<String> = [
        "com.apple.finder",
        "com.apple.dock",
        "com.apple.systemuiserver",
        "dev.kalmor.Kalmor",
        LegacyMigration.legacyBundleID
    ]

    init(settings: Settings) {
        self.settings = settings
    }

    func start() {
        guard AXIsProcessTrusted() else { return }
        stop()
        NSWorkspace.shared.runningApplications.forEach { observe($0) }
        let nc = NSWorkspace.shared.notificationCenter
        wsObservers.append(nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            if let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                self?.observe(app)
            }
        })
        wsObservers.append(nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            if let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                self?.unobserve(app.processIdentifier)
            }
        })
        Log.windows.info("AutoQuitManager started (observing \(self.observers.count) apps)")
    }

    func stop() {
        wsObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        wsObservers.removeAll()
        Array(observers.keys).forEach(unobserve)
    }

    private func observe(_ app: NSRunningApplication, isRetry: Bool = false) {
        let pid = app.processIdentifier
        guard app.activationPolicy == .regular, pid != getpid(), observers[pid] == nil else { return }
        if let id = app.bundleIdentifier, Self.alwaysExcluded.contains(id) { return }

        var observer: AXObserver?
        guard AXObserverCreate(pid, autoQuitWindowDestroyedCallback, &observer) == .success, let observer else { return }
        let axApp = AXUIElementCreateApplication(pid)
        // An app that is still launching may not answer; never hold the main thread for it.
        AXUIElementSetMessagingTimeout(axApp, 0.25)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let err = AXObserverAddNotification(observer, axApp, kAXUIElementDestroyedNotification as CFString, refcon)
        guard err == .success else {
            if err == .cannotComplete, !isRetry {
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self, weak app] in
                    if let self, let app, !app.isTerminated { self.observe(app, isRetry: true) }
                }
            }
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        observers[pid] = observer
    }

    private func unobserve(_ pid: pid_t) {
        guard let obs = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
    }

    fileprivate func elementDestroyed(_ element: AXUIElement) {
        guard settings.autoQuitOnLastWindowClosed else { return }
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        guard pid != 0, pid != getpid() else { return }
        guard let app = NSRunningApplication(processIdentifier: pid),
              app.activationPolicy == .regular,
              !app.isTerminated else { return }

        if let id = app.bundleIdentifier {
            if Self.alwaysExcluded.contains(id) || settings.autoQuitExcludedBundleIDs.contains(id) { return }
        }

        // Wait 400 ms so apps closing a splash screen / dialog / switching windows aren't terminated prematurely.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self, weak app] in
            guard let self, let app, !app.isTerminated, !app.isHidden else { return }
            guard self.settings.autoQuitOnLastWindowClosed else { return }
            if self.countOpenWindows(for: pid) == 0 {
                let name = app.localizedName ?? "pid \(pid)"
                Log.windows.notice("AutoQuit: terminating '\(name, privacy: .public)' (0 windows remaining)")
                app.terminate()
                self.quitCount += 1
            }
        }
    }

    /// Counts remaining standard or dialog windows (including minimized windows — minimizing should NOT quit the app!).
    private func countOpenWindows(for pid: pid_t) -> Int {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.5)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement] else {
            return 1 // if AX fails to query, err on the safe side and don't quit
        }
        var count = 0
        for w in windows {
            var subroleRef: CFTypeRef?
            AXUIElementCopyAttributeValue(w, kAXSubroleAttribute as CFString, &subroleRef)
            let subrole = subroleRef as? String ?? ""
            if subrole == (kAXStandardWindowSubrole as String) || subrole == (kAXDialogSubrole as String) {
                count += 1
            }
        }
        return count
    }
}

private func autoQuitWindowDestroyedCallback(observer: AXObserver, element: AXUIElement,
                                             notification: CFString, refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    Unmanaged<AutoQuitManager>.fromOpaque(refcon).takeUnretainedValue().elementDestroyed(element)
}
