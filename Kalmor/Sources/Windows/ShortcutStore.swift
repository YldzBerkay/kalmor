import AppKit
import Carbon.HIToolbox
import Combine

/// A single customizable keyboard shortcut (keyCode + modifier flags).
struct KeyCombo: Codable, Equatable, Hashable {
    let keyCode: UInt16
    /// Raw CGEventFlags masked to [.maskControl, .maskAlternate, .maskShift, .maskCommand].
    let modifiersRaw: UInt64

    static let modifierMask: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]

    init(keyCode: UInt16, modifiers: CGEventFlags) {
        self.keyCode = keyCode
        self.modifiersRaw = modifiers.intersection(Self.modifierMask).rawValue
    }

    var modifiers: CGEventFlags { CGEventFlags(rawValue: modifiersRaw) }

    func matches(keyCode: CGKeyCode, flags: CGEventFlags) -> Bool {
        self.keyCode == keyCode && flags.intersection(Self.modifierMask).rawValue == modifiersRaw
    }

    /// Individual key tokens for crisp separate keycap badges, e.g. ["⌃", "⌥", "⌘", "↑"].
    var keyTokens: [String] {
        var tokens: [String] = []
        let m = modifiers
        if m.contains(.maskControl)   { tokens.append("⌃") }
        if m.contains(.maskAlternate) { tokens.append("⌥") }
        if m.contains(.maskShift)     { tokens.append("⇧") }
        if m.contains(.maskCommand)   { tokens.append("⌘") }
        tokens.append(Self.keyLabel(for: keyCode))
        return tokens
    }

    /// Clean macOS display string with breathing room between symbols, e.g. "⌃ ⌥ ⌘ →".
    var displayString: String {
        keyTokens.joined(separator: " ")
    }

    static func keyLabel(for code: UInt16) -> String {
        switch Int(code) {
        case kVK_LeftArrow:     return "←"
        case kVK_RightArrow:    return "→"
        case kVK_UpArrow:       return "↑"
        case kVK_DownArrow:     return "↓"
        case kVK_Return, kVK_ANSI_KeypadEnter: return "↵"
        case kVK_Delete:        return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_Space:         return "Space"
        case kVK_Tab:           return "⇥"
        case kVK_Escape:        return "⎋"
        case kVK_ANSI_Minus:    return "-"
        case kVK_ANSI_Equal:    return "+"
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        default: return "#\(code)"
        }
    }
}

/// All actions that can be bound to custom keyboard shortcuts.
enum ShortcutActionID: String, CaseIterable, Identifiable {
    // Halves
    case leftHalf, rightHalf, centerHalf, topHalf, bottomHalf
    // Quarters
    case topLeft, topRight, bottomLeft, bottomRight
    // Thirds
    case firstThird, centerThird, lastThird, firstTwoThirds, lastTwoThirds
    // Size & Position
    case maximize, almostMaximize, maximizeHeight, makeSmaller, makeLarger, center, restore
    // Displays & Tools
    case nextDisplay, previousDisplay, brightnessUp, brightnessDown, clipboardHistory

    var id: String { rawValue }

    var snapAction: SnapAction? {
        SnapAction(rawValue: rawValue)
    }

    var title: String {
        switch self {
        case .leftHalf:         return L10n.t("Sol Yarım", en: "Left Half")
        case .rightHalf:        return L10n.t("Sağ Yarım", en: "Right Half")
        case .centerHalf:       return L10n.t("Orta Yarım", en: "Center Half")
        case .topHalf:          return L10n.t("Üst Yarım", en: "Top Half")
        case .bottomHalf:       return L10n.t("Alt Yarım", en: "Bottom Half")
        case .topLeft:          return L10n.t("Sol Üst", en: "Top Left")
        case .topRight:         return L10n.t("Sağ Üst", en: "Top Right")
        case .bottomLeft:       return L10n.t("Sol Alt", en: "Bottom Left")
        case .bottomRight:      return L10n.t("Sağ Alt", en: "Bottom Right")
        case .firstThird:       return L10n.t("İlk Üçte Bir", en: "First Third")
        case .centerThird:      return L10n.t("Orta Üçte Bir", en: "Center Third")
        case .lastThird:        return L10n.t("Son Üçte Bir", en: "Last Third")
        case .firstTwoThirds:   return L10n.t("İlk İki Üçte Bir", en: "First Two Thirds")
        case .lastTwoThirds:    return L10n.t("Son İki Üçte Bir", en: "Last Two Thirds")
        case .maximize:         return L10n.t("Tamamını Kapla", en: "Maximize")
        case .almostMaximize:   return L10n.t("Neredeyse Tamamını Kapla", en: "Almost Maximize")
        case .maximizeHeight:   return L10n.t("Azami Yükseklik", en: "Maximize Height")
        case .makeSmaller:      return L10n.t("Küçült", en: "Make Smaller")
        case .makeLarger:       return L10n.t("Büyüt", en: "Make Larger")
        case .center:           return L10n.t("Orta", en: "Center")
        case .restore:          return L10n.t("Önceki Boyuta Getir", en: "Restore")
        case .nextDisplay:      return L10n.t("Sonraki Ekran", en: "Next Display")
        case .previousDisplay:  return L10n.t("Önceki Ekran", en: "Previous Display")
        case .brightnessUp:     return L10n.t("Parlaklık Artır", en: "Brightness Up")
        case .brightnessDown:   return L10n.t("Parlaklık Azalt", en: "Brightness Down")
        case .clipboardHistory: return L10n.t("Pano Geçmişi", en: "Clipboard History")
        }
    }
}

/// Persistent, live-customizable keyboard shortcut store (defaults match Rectangle).
final class ShortcutStore: ObservableObject {
    static let shared = ShortcutStore()
    private let defaultsKey = "customShortcutsV1"

    /// Currently active bindings (`nil` means unbound).
    @Published private(set) var bindings: [String: KeyCombo] = [:]

    /// Set true while the user is recording a new shortcut in Settings so SnapEventMonitor doesn't intercept it.
    var isRecording = false

    private init() {
        load()
    }

    func combo(for action: ShortcutActionID) -> KeyCombo? {
        bindings[action.rawValue]
    }

    func combo(for snap: SnapAction) -> KeyCombo? {
        bindings[snap.rawValue]
    }

    func display(for action: ShortcutActionID) -> String {
        bindings[action.rawValue]?.displayString ?? ""
    }

    func display(for snap: SnapAction) -> String {
        bindings[snap.rawValue]?.displayString ?? ""
    }

    func set(_ combo: KeyCombo?, for action: ShortcutActionID) {
        if let combo {
            // Remove duplicate binding from any other action
            for (k, v) in bindings where v == combo && k != action.rawValue {
                bindings.removeValue(forKey: k)
            }
            bindings[action.rawValue] = combo
        } else {
            bindings.removeValue(forKey: action.rawValue)
        }
        save()
    }

    func resetToDefaults() {
        bindings = Self.defaultBindings
        save()
    }

    /// Match an incoming CGEvent keyDown against all bound shortcuts.
    func match(keyCode: CGKeyCode, flags: CGEventFlags) -> ShortcutActionID? {
        for (raw, combo) in bindings where combo.matches(keyCode: keyCode, flags: flags) {
            if let id = ShortcutActionID(rawValue: raw) { return id }
        }
        return nil
    }

    private func load() {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           var decoded = try? JSONDecoder().decode([String: KeyCombo].self, from: data) {
            if !UserDefaults.standard.bool(forKey: "seededClipboardShortcutV1") {
                if decoded[ShortcutActionID.clipboardHistory.rawValue] == nil,
                   let def = Self.defaultBindings[ShortcutActionID.clipboardHistory.rawValue] {
                    decoded[ShortcutActionID.clipboardHistory.rawValue] = def
                }
                UserDefaults.standard.set(true, forKey: "seededClipboardShortcutV1")
            }
            bindings = decoded
        } else {
            bindings = Self.defaultBindings
            UserDefaults.standard.set(true, forKey: "seededClipboardShortcutV1")
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(bindings) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }

    /// Rectangle-compatible defaults + display brightness shortcuts.
    static let defaultBindings: [String: KeyCombo] = {
        let ca: CGEventFlags  = [.maskControl, .maskAlternate]
        let cas: CGEventFlags = [.maskControl, .maskAlternate, .maskShift]
        let cac: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
        return [
            ShortcutActionID.leftHalf.rawValue:        KeyCombo(keyCode: UInt16(kVK_LeftArrow), modifiers: ca),
            ShortcutActionID.rightHalf.rawValue:       KeyCombo(keyCode: UInt16(kVK_RightArrow), modifiers: ca),
            ShortcutActionID.topHalf.rawValue:         KeyCombo(keyCode: UInt16(kVK_UpArrow), modifiers: ca),
            ShortcutActionID.bottomHalf.rawValue:      KeyCombo(keyCode: UInt16(kVK_DownArrow), modifiers: ca),
            ShortcutActionID.topLeft.rawValue:         KeyCombo(keyCode: UInt16(kVK_ANSI_U), modifiers: ca),
            ShortcutActionID.topRight.rawValue:        KeyCombo(keyCode: UInt16(kVK_ANSI_I), modifiers: ca),
            ShortcutActionID.bottomLeft.rawValue:      KeyCombo(keyCode: UInt16(kVK_ANSI_J), modifiers: ca),
            ShortcutActionID.bottomRight.rawValue:     KeyCombo(keyCode: UInt16(kVK_ANSI_K), modifiers: ca),
            ShortcutActionID.firstThird.rawValue:      KeyCombo(keyCode: UInt16(kVK_ANSI_D), modifiers: ca),
            ShortcutActionID.centerThird.rawValue:     KeyCombo(keyCode: UInt16(kVK_ANSI_F), modifiers: ca),
            ShortcutActionID.lastThird.rawValue:       KeyCombo(keyCode: UInt16(kVK_ANSI_G), modifiers: ca),
            ShortcutActionID.firstTwoThirds.rawValue:  KeyCombo(keyCode: UInt16(kVK_ANSI_E), modifiers: ca),
            ShortcutActionID.lastTwoThirds.rawValue:   KeyCombo(keyCode: UInt16(kVK_ANSI_T), modifiers: ca),
            ShortcutActionID.maximize.rawValue:        KeyCombo(keyCode: UInt16(kVK_Return), modifiers: ca),
            ShortcutActionID.maximizeHeight.rawValue:  KeyCombo(keyCode: UInt16(kVK_UpArrow), modifiers: cas),
            ShortcutActionID.makeSmaller.rawValue:     KeyCombo(keyCode: UInt16(kVK_ANSI_Minus), modifiers: ca),
            ShortcutActionID.makeLarger.rawValue:      KeyCombo(keyCode: UInt16(kVK_ANSI_Equal), modifiers: ca),
            ShortcutActionID.center.rawValue:          KeyCombo(keyCode: UInt16(kVK_ANSI_C), modifiers: ca),
            ShortcutActionID.restore.rawValue:         KeyCombo(keyCode: UInt16(kVK_Delete), modifiers: ca),
            ShortcutActionID.nextDisplay.rawValue:     KeyCombo(keyCode: UInt16(kVK_RightArrow), modifiers: cac),
            ShortcutActionID.previousDisplay.rawValue: KeyCombo(keyCode: UInt16(kVK_LeftArrow), modifiers: cac),
            ShortcutActionID.brightnessUp.rawValue:     KeyCombo(keyCode: UInt16(kVK_UpArrow), modifiers: cac),
            ShortcutActionID.brightnessDown.rawValue:   KeyCombo(keyCode: UInt16(kVK_DownArrow), modifiers: cac),
            ShortcutActionID.clipboardHistory.rawValue: KeyCombo(keyCode: UInt16(kVK_ANSI_V), modifiers: ca),
        ]
    }()
}
