import Foundation

/// Puts translations back into a parsed document.
public enum DocumentAssembler {
    /// `translations[i]` is the translation of `segments[i]`; a missing entry
    /// keeps the original text there (a failed or not yet translated segment).
    /// `bilingual` writes each pairable segment as the original, a blank line,
    /// then the translation.
    public static func assemble(
        _ segments: [DocumentSegment], translations: [Int: String], bilingual: Bool = false
    ) -> String {
        var output = ""
        for (index, segment) in segments.enumerated() {
            switch segment.kind {
            case .verbatim:
                output += segment.body
            case .text:
                guard let translated = translations[index] else {
                    output += segment.prefix + segment.body
                    continue
                }
                if bilingual, segment.pairable {
                    output += segment.prefix + segment.body + "\n\n" + segment.prefix + translated
                } else {
                    output += segment.prefix + translated
                }
            }
        }
        return output
    }
}

/// Line endings: documents are processed with "\n" and written back the way
/// they came.
public enum DocumentText {
    public static func normalized(_ text: String) -> (text: String, usesCRLF: Bool) {
        // "\r\n" is a single Character in Swift, so test the scalars.
        let crlf = text.unicodeScalars.contains("\r") && text.contains("\r\n")
        guard crlf else { return (text.replacingOccurrences(of: "\r", with: "\n"), false) }
        return (text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"), true)
    }

    public static func restoringLineEndings(_ text: String, crlf: Bool) -> String {
        crlf ? text.replacingOccurrences(of: "\n", with: "\r\n") : text
    }
}
