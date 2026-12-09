import Foundation

/// Follows trackpad Space swipes from start to finish and matches each one to the Space change it causes.
///
/// macOS changes the Space only when the swipe animation ends: usually about 0.9 s after the fingers
/// lift, but up to ~5 s has been measured. A fixed "input in the last N seconds" window is therefore
/// either too short for slow animations or too generous for everything else. Instead, every finished
/// swipe is kept until the next Space change arrives and is then used up.
///
/// Pure value type with no system calls, so it can be exercised directly in tests.
struct SwipeTracker {
    /// Gesture phases carried by Dock swipe events.
    enum Phase {
        static let began: Int64 = 1
        static let changed: Int64 = 2
        static let ended: Int64 = 4
        static let cancelled: Int64 = 8
    }

    /// How long a finished swipe may wait for its Space change (longest measured: ~5 s).
    static let maxLanding: TimeInterval = 6.0
    /// With no usable phase, a gap this long between events means the fingers lifted.
    static let idleGap: TimeInterval = 0.25

    /// Swipe whose fingers are still down: first and latest event time.
    private(set) var active: (start: TimeInterval, last: TimeInterval)?
    /// End times of finished, uncancelled swipes whose Space change hasn't been seen yet, oldest first.
    private(set) var finished: [TimeInterval] = []

    /// Feed one Dock swipe event. `phase` is 0 when the event carries none.
    mutating func event(phase: Int64, at t: TimeInterval) {
        closeIfIdle(at: t)
        switch phase {
        case Phase.began:
            // A new swipe while the previous one never reported its end: count the previous as finished.
            if let a = active { finished.append(a.last) }
            active = (t, t)
        case Phase.ended:
            finished.append(t)
            active = nil
        case Phase.cancelled:
            active = nil
        default:
            if active == nil { active = (t, t) } else { active!.last = t }
        }
        prune(at: t)
    }

    /// True while a swipe is under way or a finished one still waits for its Space change.
    mutating func hasPending(at t: TimeInterval) -> Bool {
        closeIfIdle(at: t)
        prune(at: t)
        return active != nil || !finished.isEmpty
    }

    /// A Space change of `steps` Spaces happened at `t`. Returns true if a swipe accounts for it, and
    /// uses up one finished swipe per step, so a later change is not excused by the same swipe.
    mutating func consume(steps: Int, at t: TimeInterval) -> Bool {
        closeIfIdle(at: t)
        prune(at: t)
        // Only swipes that finished before the change can have caused it.
        let eligible = finished.filter { $0 <= t }.count
        if eligible > 0 {
            finished.removeFirst(min(max(1, steps), eligible))
            return true
        }
        // Fingers still down while the Space flips: the swipe is the cause, and it is not used up yet.
        return active != nil
    }

    /// Drop everything, e.g. after the input monitor was rebuilt and events may have been lost.
    mutating func reset() {
        active = nil
        finished.removeAll()
    }

    private mutating func closeIfIdle(at t: TimeInterval) {
        guard let a = active, t - a.last > Self.idleGap else { return }
        finished.append(a.last)
        active = nil
    }

    private mutating func prune(at t: TimeInterval) {
        finished.removeAll { t - $0 > Self.maxLanding }
    }
}
