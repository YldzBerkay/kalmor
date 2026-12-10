import Foundation

/// Measures how far behind the main thread is running.
///
/// Input events are stamped on their own thread with the time they really arrived, but a Space change
/// is only seen when the main thread gets to its notification. If the main thread was busy, that makes
/// the change look later than it was, and the user's own navigation would seem too old to have caused
/// it. Subtracting the measured lag puts the two on the same clock; the error left over can only make a
/// change look earlier, which favours the user.
final class MainThreadLag {
    static let shared = MainThreadLag()

    private let timer: DispatchSourceTimer
    /// Main thread only.
    private var lastLag: (at: TimeInterval, amount: TimeInterval) = (-.infinity, 0)

    private init() {
        timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "dev.kalmor.main-lag", qos: .userInteractive))
        timer.schedule(deadline: .now() + 0.05, repeating: 0.05, leeway: .milliseconds(10))
        timer.setEventHandler {
            let sent = now()
            DispatchQueue.main.async {
                let lag = now() - sent
                if lag > 0.15 { MainThreadLag.shared.lastLag = (now(), lag) }
                if lag > 1.0, now() - MainThreadLag.shared.lastLogged > 2 {
                    MainThreadLag.shared.lastLogged = now()
                    Log.input.notice("main thread was busy for \(lag.ms, privacy: .public)")
                }
            }
        }
    }

    private var started = false
    private var lastLogged: TimeInterval = -.infinity
    /// Main thread only; safe to call more than once.
    func start() {
        guard !started else { return }
        started = true
        timer.resume()
    }

    /// How long the main thread was stuck, if it has only just come back (within 0.3 s); otherwise 0.
    var recent: TimeInterval {
        now() - lastLag.at < 0.3 ? lastLag.amount : 0
    }
}
