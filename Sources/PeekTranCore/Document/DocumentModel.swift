import Foundation

/// The file types document translation reads. Plain text, Markdown and Word (`.docx`, see `DocxPackage`).
public enum DocumentFormat: String, Sendable, CaseIterable {
    case plainText
    case markdown
    case docx

    public static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd"]
    public static let textExtensions: Set<String> = ["txt", "text"]

    /// nil for anything this version cannot translate (docx, pdf, ...).
    public init?(fileExtension: String) {
        let ext = fileExtension.lowercased()
        if Self.markdownExtensions.contains(ext) {
            self = .markdown
        } else if Self.textExtensions.contains(ext) {
            self = .plainText
        } else if ext == "docx" {
            self = .docx
        } else {
            return nil
        }
    }

    public static var supportedExtensions: [String] {
        markdownExtensions.union(textExtensions).union(["docx"]).sorted()
    }
}

/// One piece of a parsed document. Joining every segment, in order, gives the
/// document back; translating replaces only the `.text` bodies. Structure
/// (line breaks, list markers, code, tables' pipes) lives in `.verbatim`
/// segments and `prefix`es, so it never depends on the backend.
public struct DocumentSegment: Equatable, Sendable {
    public enum Kind: Sendable { case verbatim, text }

    public var kind: Kind
    /// Copied unchanged before the translation ("## ", "- ", "> ").
    public var prefix: String
    /// The text itself: the original for `.text`, the whole text for `.verbatim`.
    public var body: String
    /// Whether the bilingual layout may repeat this segment as "original, then
    /// translation" (paragraphs, headings, list items — not table cells).
    public var pairable: Bool

    public static func verbatim(_ text: String) -> DocumentSegment {
        DocumentSegment(kind: .verbatim, prefix: "", body: text, pairable: false)
    }

    public static func text(_ body: String, prefix: String = "", pairable: Bool = true) -> DocumentSegment {
        DocumentSegment(kind: .text, prefix: prefix, body: body, pairable: pairable)
    }

    public var isTranslatable: Bool { kind == .text }
}

public enum DocumentError: Error, Equatable, Sendable {
    case unsupportedFormat(String)
    case unreadable
    case tooLarge(Int)
    case empty
    case nothingToTranslate
    case sameLanguage
    case cannotWrite(String)
    /// A Word file whose archive could be made to write outside its folder, is a bomb, or holds a DTD.
    case unsafeDocument
    /// Not a Word (.docx) file, or damaged: not a ZIP, no document in it, XML that does not parse.
    case notAWordFile
    /// Password-protected, or an old OLE-format file.
    case encryptedWordFile
    /// The translated Word file could not be put together.
    case cannotBuildDocument
    /// A segment came back without a URL or code span that was in the source.
    case protectedTextChanged
    /// The answer is far longer than the text: the model replied instead of translating.
    case unexpectedAnswer
}

extension DocumentError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext): return String(localized: "PeekTran can translate .txt, .md and .docx files for now (this one is .\(ext))")
        case .unreadable: return String(localized: "The file could not be read as text")
        case .tooLarge(let megabytes): return String(localized: "The file is larger than \(megabytes) MB, which is more than document translation takes")
        case .empty: return String(localized: "The file is empty")
        case .nothingToTranslate: return String(localized: "There is no text to translate in this file")
        case .sameLanguage: return String(localized: "The document is already in the target language")
        case .cannotWrite(let folder): return String(localized: "Cannot save the translation in \(folder)")
        case .unsafeDocument: return String(localized: "This Word file looks damaged or unsafe (unusual file names, size or content), so it was not opened")
        case .notAWordFile: return String(localized: "This is not a readable Word (.docx) file. It may be damaged, or not a Word document.")
        case .encryptedWordFile: return String(localized: "This Word file is password-protected (or in the old .doc format), which PeekTran cannot open")
        case .cannotBuildDocument: return String(localized: "The translated Word file could not be put together")
        case .protectedTextChanged: return String(localized: "A link or code span was changed by the translation")
        case .unexpectedAnswer: return String(localized: "The service answered with something that is not a translation of the text")
        }
    }
}

extension DocumentSegment {
    /// Text worth sending to a backend: anything with a letter in it, except a
    /// lone Latin letter ("A", "x", "B."): a bullet, grade or variable has nothing to
    /// translate, and a chat model answers it with an instruction instead.
    static func hasTranslatableText(_ text: String) -> Bool {
        let letters = text.filter { $0.isLetter }
        guard let first = letters.first else { return false }
        return letters.count > 1 || !first.isASCII
    }
}
