import Foundation

/// One window as the window server lists it. `spaces` is empty when the server did not say.
struct WindowCandidate {
    let id: UInt32
    let pid: Int32
    let layer: Int
    let width: Double
    let height: Double
    let spaces: [UInt64]

    /// A normal document/app window: layer 0 and big enough not to be a tooltip, badge or helper strip.
    var isRealWindow: Bool { layer == 0 && width >= 100 && height >= 100 }
}

/// Chooses which window to focus. Pure logic, so it can be tested without a window server.
enum WindowPicker {
    /// The window whose focusing makes macOS go straight to `target`: the app's largest real window
    /// there. Nil when the app also has a real window on `current` (macOS would focus that one and
    /// stay put), when `target` is `current`, or when it has no window on `target`.
    static func leading(_ windows: [WindowCandidate], pid: Int32, to target: UInt64, from current: UInt64) -> UInt32? {
        guard target != current else { return nil }
        var best: (id: UInt32, area: Double)?
        for w in windows where w.pid == pid && w.isRealWindow {
            if w.spaces.contains(current) { return nil }   // includes windows shown on every Space
            if w.spaces.contains(target), w.width * w.height > (best?.area ?? 0) {
                best = (w.id, w.width * w.height)
            }
        }
        return best?.id
    }

    /// The app's frontmost real window in a front-to-back list of the windows on screen.
    static func front(_ windowsFrontToBack: [WindowCandidate], pid: Int32) -> UInt32? {
        windowsFrontToBack.first { $0.pid == pid && $0.isRealWindow }?.id
    }
}
