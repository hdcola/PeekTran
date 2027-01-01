import Foundation

/// The file types document translation reads. Plain text, Markdown, Word (`.docx`, see `DocxPackage`) and
/// PDF (`.pdf`, see `PDFTextReader`: a reading version in Markdown, not the layout) and EPUB (`.epub`, see `EpubPackage`).
public enum DocumentFormat: String, Sendable, CaseIterable {
    case plainText
    case markdown
    case docx
    case pdf
    case epub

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
        } else if ext == "pdf" {
            self = .pdf
        } else if ext == "epub" {
            self = .epub
        } else {
            return nil
        }
    }

    /// The extension of the file a translation is saved as: Word stays Word; a PDF becomes a Markdown
    /// reading version (its layout is not rebuilt). `nil` keeps the original's.
    public var outputExtension: String? { self == .pdf ? "md" : nil }

    public static var supportedExtensions: [String] {
        markdownExtensions.union(textExtensions).union(["docx", "pdf", "epub"]).sorted()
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
    /// The text is plain (it came out of a PDF), written into Markdown: the assembler backslash-escapes
    /// what Markdown would read as formatting, in the original and in the translation.
    public var escapesMarkdown = false

    public static func verbatim(_ text: String) -> DocumentSegment {
        DocumentSegment(kind: .verbatim, prefix: "", body: text, pairable: false)
    }

    public static func text(_ body: String, prefix: String = "", pairable: Bool = true, escapesMarkdown: Bool = false) -> DocumentSegment {
        DocumentSegment(kind: .text, prefix: prefix, body: body, pairable: pairable, escapesMarkdown: escapesMarkdown)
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
    /// Not a PDF, or damaged: no PDF header, or PDFKit cannot open it, or it has no pages.
    case notAPDFFile
    /// A PDF that needs a password to open.
    case encryptedPDF
    /// A PDF without a text layer: pictures of pages.
    case scannedPDF
    /// A PDF whose owner does not allow copying its text.
    case copyRestrictedPDF
    case tooManyPages(Int)
    /// An EPUB whose archive could be made to write outside its folder, is a bomb, or holds entity declarations.
    case unsafeEpub
    /// Not an EPUB, or damaged: not a ZIP, no container or package file, nothing readable in its spine.
    case notAnEpubFile
    /// An EPUB with DRM (encrypted chapters, or an encrypted ZIP).
    case encryptedEpub
    /// The translated EPUB could not be put together.
    case cannotBuildEpub
}

extension DocumentError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext): return String(localized: "PeekTran can translate .txt, .md, .docx, .pdf and .epub files for now (this one is .\(ext))")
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
        case .notAPDFFile: return String(localized: "This is not a readable PDF file. It may be damaged, or not a PDF.")
        case .encryptedPDF: return String(localized: "This PDF is password-protected, which PeekTran cannot open. Save an unprotected copy first (for example, open it, then Print → Save as PDF).")
        case .scannedPDF: return String(localized: "This PDF has no text in it: it looks like a scan, pictures of pages. PeekTran reads the text inside a PDF and cannot recognise text in pictures yet.")
        case .tooManyPages(let pages): return String(localized: "This PDF has more than \(pages) pages, which is more than document translation takes")
        case .unsafeEpub: return String(localized: "This EPUB looks damaged or unsafe (unusual file names, size or content), so it was not opened")
        case .notAnEpubFile: return String(localized: "This is not a readable EPUB file. It may be damaged, or not an EPUB book.")
        case .encryptedEpub: return String(localized: "This EPUB is protected by DRM (its chapters are encrypted), which PeekTran cannot open. Only books without DRM can be translated.")
        case .cannotBuildEpub: return String(localized: "The translated EPUB file could not be put together")
        case .copyRestrictedPDF: return String(localized: "The owner of this PDF does not allow copying its text, so PeekTran does not read it.")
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
