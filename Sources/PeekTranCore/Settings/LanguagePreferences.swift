import Combine
import Foundation

enum PersistedLanguageKey {
    static let myLanguageCode = "org.hdcola.peektran.myLanguageCode"
    static let foreignLanguageCode = "org.hdcola.peektran.foreignLanguageCode"
}

/// The one place the user's languages live: "my language" and "foreign
/// language" (see `SelectionLanguageDirection` for how they pick a direction).
///
/// Codes are full BCP-47-ish locales (`zh-CN`, `en-US`); comparing "same
/// language" is coarsened on demand by `SelectionLanguageDirection.isSameLanguage`.
@MainActor
public final class LanguagePreferences: ObservableObject {
    public static let defaultMine = "zh-CN"
    public static let defaultForeign = "en-US"

    @Published public var myLanguageCode: String {
        didSet { defaults.set(myLanguageCode, forKey: PersistedLanguageKey.myLanguageCode) }
    }
    @Published public var foreignLanguageCode: String {
        didSet { defaults.set(foreignLanguageCode, forKey: PersistedLanguageKey.foreignLanguageCode) }
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func code(_ key: String, fallback: String) -> String {
            let value = defaults.string(forKey: key)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return value.isEmpty ? fallback : value
        }
        myLanguageCode = code(PersistedLanguageKey.myLanguageCode, fallback: Self.defaultMine)
        foreignLanguageCode = code(PersistedLanguageKey.foreignLanguageCode, fallback: Self.defaultForeign)
    }
}
