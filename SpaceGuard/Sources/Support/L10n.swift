import Foundation

/// Supported UI languages. Contributors can add new languages by adding a case here
/// and providing a dictionary in `communityTranslations` (see README.md → Contributing).
enum AppLanguage: String, CaseIterable, Identifiable {
    case system = "system"
    case english = "en"
    case turkish = "tr"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system:  return L10n.t("Sistem Dili", en: "System Default")
        case .english: return "English"
        case .turkish: return "Türkçe"
        }
    }
}

/// Lightweight, contributor-friendly localization helper.
/// Automatically follows macOS system language (`tr` → Turkish, all others → English)
/// or uses the user's manual selection in Settings › General.
enum L10n {
    static var resolvedCode: String {
        let pref = Settings.shared.appLanguage
        if pref != AppLanguage.system.rawValue { return pref }
        let preferred = Locale.preferredLanguages.first ?? "en"
        if preferred.hasPrefix("tr") { return "tr" }
        return "en"
    }

    static var isTurkish: Bool { resolvedCode == "tr" }

    /// Primary localization entry point.
    /// Contributors adding a new language (e.g. `de`, `fr`, `es`, `ja`) can map English source strings
    /// in `communityTranslations[langCode]` and submit a Pull Request!
    static func t(_ tr: String, en: String) -> String {
        let code = resolvedCode
        if code == "tr" { return tr }
        if code == "en" { return en }
        return communityTranslations[code]?[en] ?? en
    }

    /// Community-contributed translations keyed by ISO 639-1 language code → [English: Translated].
    /// Want Kalmor in your language? Fork the repo, add your language code here + in `AppLanguage`, and open a PR!
    static let communityTranslations: [String: [String: String]] = [:]
}
