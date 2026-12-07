import Foundation
import CoreGraphics

/// One entry of System Settings › Keyboard › Keyboard Shortcuts (com.apple.symbolichotkeys).
struct SymbolicHotKey: CustomStringConvertible {
    let id: Int
    let enabled: Bool
    let keyCode: CGKeyCode
    /// NSEvent/CGEvent modifier bits exactly as stored by System Settings (may include fn/numpad bits).
    let modifiers: CGEventFlags

    /// Only ⌃⌥⇧⌘ — used when matching physical key presses.
    var coreModifiers: CGEventFlags { modifiers.intersection(SymbolicHotKeys.coreMask) }

    var description: String { "#\(id)(key \(keyCode), mods 0x\(String(modifiers.rawValue, radix: 16)), \(enabled ? "on" : "off"))" }
}

/// Reads the user's Mission Control shortcuts so we can (a) post exactly the keys they configured
/// and (b) recognise those keys as intentional navigation in the input monitor.
struct SymbolicHotKeys {
    // Well-known IDs in com.apple.symbolichotkeys.plist
    static let missionControl = 32, missionControlAlt = 34
    static let appWindows = 33, appWindowsAlt = 35
    static let showDesktop = 36, showDesktopAlt = 37
    static let spotlight = 64
    static let moveLeftSpace = 79, moveLeftSpaceAlt = 80
    static let moveRightSpace = 81, moveRightSpaceAlt = 82
    static let desktop1 = 118          // "Switch to Desktop 1" … desktop1+15 = Desktop 16

    static let coreMask: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]

    /// IDs whose key presses mean "the user is navigating Spaces/Mission Control right now".
    static let navigationIDs: Set<Int> = {
        var s: Set<Int> = [missionControl, missionControlAlt, appWindows, appWindowsAlt,
                           showDesktop, showDesktopAlt, moveLeftSpace, moveLeftSpaceAlt,
                           moveRightSpace, moveRightSpaceAlt]
        for i in 0..<16 { s.insert(desktop1 + i) }
        return s
    }()

    let entries: [Int: SymbolicHotKey]

    static func load() -> SymbolicHotKeys {
        let domain = "com.apple.symbolichotkeys" as CFString
        CFPreferencesAppSynchronize(domain)
        let raw = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, domain) as? [String: Any] ?? [:]

        var entries: [Int: SymbolicHotKey] = [:]
        for (key, value) in raw {
            guard let id = Int(key), let dict = value as? [String: Any] else { continue }
            let enabled = (dict["enabled"] as? NSNumber)?.boolValue ?? false
            guard let v = dict["value"] as? [String: Any],
                  let params = v["parameters"] as? [NSNumber], params.count >= 3 else {
                // Entry present but without a key binding: record enabled flag only.
                continue
            }
            let keyCode = params[1].intValue
            guard keyCode >= 0, keyCode < 0xFFFF else { continue }
            entries[id] = SymbolicHotKey(id: id, enabled: enabled, keyCode: CGKeyCode(keyCode),
                                         modifiers: CGEventFlags(rawValue: params[2].uint64Value))
        }

        // macOS defaults when the user never touched these entries (plist has no row):
        // ⌃← / ⌃→ are ON by default, "Switch to Desktop N" is OFF by default (so: absent = disabled).
        let ctrlFn = CGEventFlags(rawValue: 0x840000) // control | secondaryFn, as macOS stores arrows
        if entries[moveLeftSpace] == nil, raw["\(moveLeftSpace)"] == nil {
            entries[moveLeftSpace] = SymbolicHotKey(id: moveLeftSpace, enabled: true, keyCode: 123, modifiers: ctrlFn)
        }
        if entries[moveRightSpace] == nil, raw["\(moveRightSpace)"] == nil {
            entries[moveRightSpace] = SymbolicHotKey(id: moveRightSpace, enabled: true, keyCode: 124, modifiers: ctrlFn)
        }
        if entries[missionControl] == nil, raw["\(missionControl)"] == nil {
            entries[missionControl] = SymbolicHotKey(id: missionControl, enabled: true, keyCode: 126, modifiers: ctrlFn)
        }
        if entries[appWindows] == nil, raw["\(appWindows)"] == nil {
            entries[appWindows] = SymbolicHotKey(id: appWindows, enabled: true, keyCode: 125, modifiers: ctrlFn)
        }
        if entries[spotlight] == nil, raw["\(spotlight)"] == nil {
            entries[spotlight] = SymbolicHotKey(id: spotlight, enabled: true, keyCode: 49, modifiers: .maskCommand)
        }
        return SymbolicHotKeys(entries: entries)
    }

    func enabled(_ id: Int) -> SymbolicHotKey? {
        guard let e = entries[id], e.enabled else { return nil }
        return e
    }

    /// "Switch to Desktop N" (1-based), if the user enabled it.
    func desktopShortcut(_ n: Int) -> SymbolicHotKey? {
        guard (1...16).contains(n) else { return nil }
        return enabled(Self.desktop1 + n - 1)
    }

    var moveLeft: SymbolicHotKey? { enabled(Self.moveLeftSpace) }
    var moveRight: SymbolicHotKey? { enabled(Self.moveRightSpace) }

    /// Number of contiguous "Switch to Desktop 1…N" shortcuts that are enabled.
    var enabledDesktopShortcutCount: Int {
        var n = 0
        while n < 16, desktopShortcut(n + 1) != nil { n += 1 }
        return n
    }

    /// Does this physical key press match an enabled navigation shortcut?
    func matchesNavigation(keyCode: CGKeyCode, flags: CGEventFlags) -> Int? {
        let pressed = flags.intersection(Self.coreMask)
        for id in Self.navigationIDs {
            if let e = enabled(id), e.keyCode == keyCode, e.coreModifiers == pressed { return id }
        }
        return nil
    }

    func matches(_ id: Int, keyCode: CGKeyCode, flags: CGEventFlags) -> Bool {
        guard let e = enabled(id) else { return false }
        return e.keyCode == keyCode && e.coreModifiers == flags.intersection(Self.coreMask)
    }
}
