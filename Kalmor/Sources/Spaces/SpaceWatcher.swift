import AppKit

/// A detected Space change on one display.
struct SpaceChange: CustomStringConvertible {
    let displayID: String
    let fromID: CGSSpaceID
    let toID: CGSSpaceID
    /// Resolved against the snapshot taken BEFORE the change (nil if the space no longer exists).
    let from: SpaceInfo?
    /// Resolved against the snapshot taken AFTER the change.
    let to: SpaceInfo?
    let before: SpacesSnapshot
    let after: SpacesSnapshot
    let at: TimeInterval

    /// Previous space was destroyed (e.g. a full-screen app exited) — nothing to go back to.
    var fromSpaceStillExists: Bool { after.allSpaceIDs.contains(fromID) }
    /// Destination space did not exist before (e.g. an app just entered full screen).
    var toSpaceIsNew: Bool { !before.allSpaceIDs.contains(toID) }

    var description: String {
        "display \(displayID.prefix(8)): \(from.map(String.init(describing:)) ?? "#\(fromID)") → \(to.map(String.init(describing:)) ?? "#\(toID)")"
    }
}

/// Tracks the current Space of every display and reports changes.
///
/// `NSWorkspace.activeSpaceDidChangeNotification` only says "something changed", so on every
/// notification we take a fresh CGS snapshot and diff the per-display current space against the
/// previous snapshot. This handles "Displays have separate Spaces" (only one display changes) and
/// full-screen spaces (they appear/disappear in the strip).
///
/// Measured on macOS 27: for app-triggered jumps the notification arrives ~60 ms after the
/// WindowServer flips the Space, so polling CGS does not detect anything sooner (tried, removed).
/// The ~1 s spent on the wrong Space is the Dock finishing the inbound animation before it runs
/// our switch-back shortcut (it queues key presses made during an animation).
final class SpaceWatcher {
    var onChange: ((SpaceChange) -> Void)?

    private let provider: SpaceProviding
    private(set) var current: SpacesSnapshot?
    private var observers: [NSObjectProtocol] = []

    init(provider: SpaceProviding) { self.provider = provider }

    func start() {
        current = provider.snapshot()
        Log.spaces.info("initial spaces: \(self.current?.debugDescription ?? "<unavailable>", privacy: .public)")
        Log.spaces.info("screensHaveSeparateSpaces=\(NSScreen.screensHaveSeparateSpaces, privacy: .public)")

        let wsnc = NSWorkspace.shared.notificationCenter
        observers.append(wsnc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.detect(source: "notification")
        })

    }

    func stop() {
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
    }

    /// Fresh snapshot WITHOUT replacing the baseline used for change detection.
    func peek() -> SpacesSnapshot? { provider.snapshot() }

    /// Re-read topology without emitting a change (after wake, display reconfiguration, …).
    func resync(reason: String) {
        current = provider.snapshot()
        Log.spaces.info("resync (\(reason, privacy: .public)): \(self.current?.debugDescription ?? "<unavailable>", privacy: .public)")
    }

    private func detect(source: String) {
        let t = now()
        guard let new = provider.snapshot() else {
            Log.spaces.error("space change (\(source, privacy: .public)) but snapshot unavailable (private API failure?)")
            return
        }
        guard let old = current else { current = new; return }
        current = new

        let oldCur = old.currentByDisplay
        var changes: [SpaceChange] = []
        for d in new.displays {
            guard let prev = oldCur[d.displayID] else { continue } // display just appeared
            if prev != d.currentSpaceID {
                changes.append(SpaceChange(displayID: d.displayID, fromID: prev, toID: d.currentSpaceID,
                                           from: old.space(prev), to: new.space(d.currentSpaceID),
                                           before: old, after: new, at: t - MainThreadLag.shared.recent))
            }
        }

        if changes.isEmpty {
            // Focus moved between displays, or a change we could not attribute.
            Log.spaces.debug("\(source, privacy: .public): no per-display change (active \(old.activeSpaceID ?? 0) → \(new.activeSpaceID ?? 0)); spaces: \(new.debugDescription, privacy: .public)")
            return
        }
        for c in changes {
            Log.spaces.info("space change [\(source, privacy: .public)] \(c.description, privacy: .public)")
            onChange?(c)
        }
    }
}
