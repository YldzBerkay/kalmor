import Foundation
import os

/// Central os.Logger categories.
///
/// Stream everything while reproducing a misdetection:
///   log stream --level debug --predicate 'subsystem == "dev.spaceguard.SpaceGuard"'
/// Or filter one category, e.g. decisions only:
///   log stream --level debug --predicate 'subsystem == "dev.spaceguard.SpaceGuard" AND category == "decision"'
enum Log {
    static let subsystem = Bundle.main.bundleIdentifier ?? "dev.spaceguard.SpaceGuard"

    static let app        = Logger(subsystem: subsystem, category: "app")
    static let cgs        = Logger(subsystem: subsystem, category: "cgs")
    static let spaces     = Logger(subsystem: subsystem, category: "spaces")
    static let input      = Logger(subsystem: subsystem, category: "input")
    static let activation = Logger(subsystem: subsystem, category: "activation")
    static let decision   = Logger(subsystem: subsystem, category: "decision")
    static let switcher   = Logger(subsystem: subsystem, category: "switcher")
    static let prevention = Logger(subsystem: subsystem, category: "prevention")
    static let monitors   = Logger(subsystem: subsystem, category: "monitors")
    static let windows    = Logger(subsystem: subsystem, category: "windows")
    static let tools      = Logger(subsystem: subsystem, category: "tools")
}

/// Monotonic clock in seconds (unaffected by wall-clock changes). Used for all timing decisions.
@inline(__always) func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

extension TimeInterval {
    /// "123ms" – for log lines.
    var ms: String { self.isFinite ? "\(Int((self * 1000).rounded()))ms" : "∞" }
}
