import Foundation

/// A BCP-47-ish language tag paired with a localized display name, for the
/// quick-pick lists.
public struct LanguageOption: Identifiable, Hashable, Sendable {
    public let code: String
    public let displayName: String
    public var id: String { code }

    public init(code: String, displayName: String) {
        self.code = code
        self.displayName = displayName
    }
}

/// Single source of truth for the language quick-pick list (the panel's target
/// menu and Settings' language pickers). A curated subset, not exhaustive.
public enum LanguageCatalog {
    public static let common: [LanguageOption] = [
        LanguageOption(code: "zh-CN", displayName: String(localized: "Simplified Chinese")),
        LanguageOption(code: "zh-TW", displayName: String(localized: "Traditional Chinese")),
        LanguageOption(code: "yue-CN", displayName: String(localized: "Cantonese")),
        LanguageOption(code: "en-US", displayName: String(localized: "English")),
        LanguageOption(code: "ja-JP", displayName: String(localized: "Japanese")),
        LanguageOption(code: "ko-KR", displayName: String(localized: "Korean")),
        LanguageOption(code: "fr-FR", displayName: String(localized: "French")),
        LanguageOption(code: "de-DE", displayName: String(localized: "German")),
        LanguageOption(code: "es-ES", displayName: String(localized: "Spanish")),
        LanguageOption(code: "it-IT", displayName: String(localized: "Italian")),
        LanguageOption(code: "pt-PT", displayName: String(localized: "Portuguese")),
        LanguageOption(code: "hi-IN", displayName: String(localized: "Hindi")),
        LanguageOption(code: "ru-RU", displayName: String(localized: "Russian")),
        LanguageOption(code: "ar-SA", displayName: String(localized: "Arabic")),
        LanguageOption(code: "vi-VN", displayName: String(localized: "Vietnamese")),
        LanguageOption(code: "th-TH", displayName: String(localized: "Thai")),
    ]

    /// The localized display name for `code`, or `code` itself for a custom
    /// locale outside `common`.
    public static func displayName(for code: String) -> String {
        common.first { $0.code == code }?.displayName ?? code
    }

    /// Like `displayName(for:)`, but also names the tags `NLLanguageRecognizer`
    /// produces — `en`, `zh-Hant`, `nl`, ... — instead of echoing them back:
    /// the catalog's name when it lists the language, else the system's
    /// name for it in the app's UI language.
    public static func localizedName(for code: String) -> String {
        if let exact = common.first(where: { $0.code == code }) {
            return exact.displayName
        }
        // NaturalLanguage names Chinese by script (`zh-Hant`), the catalog
        // by region (`zh-TW`).
        let lowered = code.lowercased().replacingOccurrences(of: "_", with: "-")
        if lowered.contains("hant") || lowered == "zh-tw" {
            return String(localized: "Traditional Chinese")
        }
        // Cantonese counts as Chinese for `isSameLanguage`, but has a
        // catalog entry of its own.
        if lowered.hasPrefix("yue") || lowered == "zh-hk" {
            return displayName(for: "yue-CN")
        }
        if let sameLanguage = common.first(where: { SelectionLanguageDirection.isSameLanguage($0.code, code) }) {
            return sameLanguage.displayName
        }
        // The app's UI language (what `String(localized:)` resolved to), which
        // can differ from `Locale.current` when the UI falls back to English.
        let uiLanguage = Bundle.main.preferredLocalizations.first ?? "en"
        let locale = Locale(identifier: uiLanguage)
        guard let name = locale.localizedString(forIdentifier: code) else { return code }
        // French writes language names in lower case; capitalise like the catalog's.
        return name.prefix(1).uppercased(with: locale) + name.dropFirst()
    }
}
