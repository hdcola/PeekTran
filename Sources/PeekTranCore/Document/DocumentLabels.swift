import Foundation

/// Window texts that depend on a count or on what has been saved. Separate keys for one and
/// several, so "1 paragraph" is not "1 paragraphs" (the app's strings are plain `.strings`).
public enum DocumentLabels {
    /// "3 / 10 paragraphs", "0 / 1 paragraph".
    public static func progress(done: Int, total: Int) -> String {
        total == 1 ? String(localized: "\(done) / \(total) paragraph") : String(localized: "\(done) / \(total) paragraphs")
    }

    public static func toTranslate(_ count: Int) -> String {
        count == 1 ? String(localized: "\(count) paragraph to translate") : String(localized: "\(count) paragraphs to translate")
    }

    /// One line of the unsaved-translations list.
    public static func savedParagraphs(_ count: Int) -> String {
        count == 1 ? String(localized: "\(count) paragraph translated") : String(localized: "\(count) paragraphs translated")
    }

    public static func failed(_ count: Int) -> String {
        count == 1
            ? String(localized: "\(count) paragraph could not be translated and keeps its original text")
            : String(localized: "\(count) paragraphs could not be translated and keep their original text")
    }

    /// The same for a table recognised in a screenshot.
    public static func failedCells(_ count: Int) -> String {
        count == 1
            ? String(localized: "\(count) cell could not be translated and keeps its original text")
            : String(localized: "\(count) cells could not be translated and keep their original text")
    }

    /// The headline of a finished translation, by what has been written.
    public static func translatedStatus(saved: Set<DocumentOutput.Kind>) -> String {
        switch (saved.contains(.translation), saved.contains(.bilingual)) {
        case (false, false): return String(localized: "Translated — not saved yet")
        case (true, false): return String(localized: "Translated — translation saved")
        case (false, true): return String(localized: "Translated — bilingual version saved")
        case (true, true): return String(localized: "Translated — both versions saved")
        }
    }
}
