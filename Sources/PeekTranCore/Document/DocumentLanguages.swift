import Foundation

/// Which language a document is translated into when the user has not chosen yet.
/// Only document translation uses it; the languages in Settings are not changed.
public enum DocumentLanguages {
    public static let lastTargetKey = "org.hdcola.peektran.document.lastTarget"
    public static let firstChoice = "en-US"

    /// A document in another language goes into the user's language. A document in the user's own
    /// language goes into the language last chosen for a document (if it is another language than
    /// the document's), else English (else the second language of Settings when the user's
    /// language is English itself).
    public static func defaultTarget(detected: String?, my: String, foreign: String, lastTarget: String?) -> String {
        guard let detected, SelectionLanguageDirection.isSameLanguage(detected, my) else { return my }
        if let last = lastTarget, !last.isEmpty, !SelectionLanguageDirection.isSameLanguage(last, my) { return last }
        if !SelectionLanguageDirection.isSameLanguage(firstChoice, my) { return firstChoice }
        return foreign
    }

    /// The catalog's code for `code`'s language if it lists it (`en` → `en-US`), else `code`.
    public static func catalogCode(for code: String) -> String {
        let primary = { (c: String) in c.lowercased().split(separator: "-").first.map(String.init) ?? c.lowercased() }
        if let exact = LanguageCatalog.common.first(where: { $0.code.lowercased() == code.lowercased() }) { return exact.code }
        if primary(code) == "zh" {
            let tag = AppleLanguageMapping.identifier(forCode: code)
            return tag == "zh-Hant" ? "zh-TW" : "zh-CN"
        }
        return LanguageCatalog.common.first { primary($0.code) == primary(code) }?.code ?? code
    }
}
