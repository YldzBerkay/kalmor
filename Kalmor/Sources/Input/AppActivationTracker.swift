import AppKit

struct ActivationRecord: CustomStringConvertible {
    let bundleID: String?
    let name: String
    let pid: pid_t
    let time: TimeInterval
    var description: String { "\(name) (\(bundleID ?? "no bundle id"), pid \(pid))" }
}

/// Remembers recent app activations so a Space change can be attributed to the app that caused it.
final class AppActivationTracker {
    private(set) var recent: [ActivationRecord] = []
    private var observer: NSObjectProtocol?

    func start() {
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let rec = ActivationRecord(bundleID: app.bundleIdentifier, name: app.localizedName ?? "?",
                                       pid: app.processIdentifier, time: now() - MainThreadLag.shared.recent)
            self?.recent.append(rec)
            if (self?.recent.count ?? 0) > 32 { self?.recent.removeFirst() }
            Log.activation.debug("activated \(rec.description, privacy: .public)")
        }
    }

    func stop() {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
    }

    /// Most recent activation within [t - before, t + after]; falls back to the frontmost app.
    /// WindowServer can take 0.6–0.9 s between SETFRONT and current space changed, so look back 1.5 s.
    func trigger(around t: TimeInterval, before: TimeInterval = 1.5, after: TimeInterval = 0.4) -> ActivationRecord? {
        if let rec = recent.last(where: { $0.time >= t - before && $0.time <= t + after }) { return rec }
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return ActivationRecord(bundleID: app.bundleIdentifier, name: app.localizedName ?? "?",
                                pid: app.processIdentifier, time: t)
    }
}
