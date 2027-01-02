import Foundation

/// Finds the other file of a pair by the names PeekTran gives its exports (`report.pdf` ↔ `report.zh-Hans.pdf`, see
/// `DocumentOutput.candidateURL`).
///
/// It only asks whether a file of a given name exists. In Downloads, Desktop and Documents macOS asks the user for
/// permission before an app may list the folder, or read a file there that the user did not choose (its extended
/// attributes too); asking for one name does neither.
public struct PDFPairFinder: Sendable {
    public struct Translation: Equatable, Sendable {
        public let url: URL
        /// The language part of the name: `en`, `zh-Hans`, ...
        public let tag: String

        public init(url: URL, tag: String) { self.url = url; self.tag = tag }
    }

    /// The languages of the quick-pick list, in its order.
    private let listed: [String]
    /// Every tag a name may end in: the listed ones, the user's own and the two-letter ISO 639 codes.
    private let tags: Set<String>
    /// Tried in this order when there are several translations.
    private let preferred: [String]
    private let exists: @Sendable (URL) -> Bool

    /// - Parameters:
    ///   - lastTag: the language of the translation compared last.
    ///   - myLanguageCode: "My language", used when there is no such record.
    public init(lastTag: String?, myLanguageCode: String, otherCodes: [String] = [],
                exists: @escaping @Sendable (URL) -> Bool = PDFPairFinder.isFile) {
        var listed: [String] = []
        for option in LanguageCatalog.common {
            let tag = DocumentOutput.fileTag(forCode: option.code)
            if !listed.contains(tag) { listed.append(tag) }
        }
        self.listed = listed
        let own = ([myLanguageCode] + otherCodes).map(DocumentOutput.fileTag(forCode:))
        let iso = Locale.LanguageCode.isoLanguageCodes.map(\.identifier).filter { $0.count == 2 }
        tags = Set(listed + own + iso)
        preferred = [lastTag, DocumentOutput.fileTag(forCode: myLanguageCode)].compactMap { $0 }
        self.exists = exists
    }

    public static let isFile: @Sendable (URL) -> Bool = { url in
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && !directory.boolValue
    }

    /// `report.zh-Hans.pdf` or `report.zh-Hans 2.pdf` → (`report`, `zh-Hans`). `report.v2.pdf` → nil.
    private func split(_ url: URL) -> (stem: String, tag: String)? {
        guard url.pathExtension.lowercased() == "pdf" else { return nil }
        let name = url.deletingPathExtension().lastPathComponent
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return nil }
        var tag = String(name[name.index(after: dot)...])
        // A second export of the same language is numbered.
        if let space = tag.lastIndex(of: " "), let number = Int(tag[tag.index(after: space)...]), number > 1 {
            tag = String(tag[..<space])
        }
        guard tags.contains(tag) else { return nil }
        return (String(name[..<dot]), tag)
    }

    public func languageTag(of url: URL) -> String? { split(url)?.tag }

    /// The original a translation was made from, if it is beside it.
    public func original(of translation: URL) -> URL? {
        guard let (stem, _) = split(translation) else { return nil }
        let url = translation.deletingLastPathComponent().appendingPathComponent(stem + ".pdf")
        return exists(url) ? url : nil
    }

    /// The translations beside `original`, one per language (the highest numbered), in the quick-pick list's order.
    public func translations(of original: URL) -> [Translation] {
        guard original.pathExtension.lowercased() == "pdf" else { return [] }
        let folder = original.deletingLastPathComponent()
        let stem = original.deletingPathExtension().lastPathComponent
        func file(_ tag: String, _ number: Int) -> URL {
            folder.appendingPathComponent(stem + "." + tag + (number > 1 ? " \(number)" : "") + ".pdf")
        }
        let order = listed + tags.subtracting(listed).sorted()
        return order.compactMap { tag in
            let first = file(tag, 1)
            let hasFirst = exists(first)
            // Numbered names are only worth asking for where they are likely: this keeps the questions in the hundreds.
            if hasFirst || listed.contains(tag) || preferred.contains(tag) {
                for number in stride(from: 9, through: 2, by: -1) where exists(file(tag, number)) {
                    return Translation(url: file(tag, number), tag: tag)
                }
            }
            return hasFirst ? Translation(url: first, tag: tag) : nil
        }
    }

    /// The translation to fill in when there are several.
    public func preferredTranslation(in translations: [Translation]) -> Translation? {
        preferred.lazy.compactMap { tag in translations.first { $0.tag == tag } }.first ?? translations.first
    }
}

/// The two files of "Compare Two PDFs". Choosing one fills in the other when it is found beside it; a file the user chose
/// is never replaced that way.
public struct PDFPairSelection: Equatable, Sendable {
    public enum Side: Equatable, Sendable {
        case original, translation
        var other: Side { self == .original ? .translation : .original }
    }

    public struct Pick: Equatable, Sendable {
        public let url: URL
        /// Filled in by PeekTran, not chosen by the user.
        public let isAutomatic: Bool
    }

    public private(set) var original: Pick?
    public private(set) var translation: Pick?
    /// The translations found beside the original, to choose between by language.
    public private(set) var translations: [PDFPairFinder.Translation] = []
    /// The side that was looked for and not found.
    public private(set) var notFound: Side?

    public init() {}

    public subscript(side: Side) -> Pick? {
        get { side == .original ? original : translation }
        set { if side == .original { original = newValue } else { translation = newValue } }
    }

    /// The user chose `url` for `side`.
    public mutating func choose(_ url: URL, for side: Side, finder: PDFPairFinder) {
        self[side] = Pick(url: url, isAutomatic: false)
        translations = []
        notFound = nil
        if let other = self[side.other], !other.isAutomatic { return }
        self[side.other] = nil

        // The chosen file may belong on the other side (a translation chosen as the original): look both ways.
        for role in [side, side.other] {
            if role == .original {
                let found = finder.translations(of: url)
                guard let best = finder.preferredTranslation(in: found) else { continue }
                original = Pick(url: url, isAutomatic: false)
                translation = Pick(url: best.url, isAutomatic: true)
                translations = found
                return
            } else if let source = finder.original(of: url) {
                translation = Pick(url: url, isAutomatic: false)
                original = Pick(url: source, isAutomatic: true)
                return
            }
        }
        notFound = side.other
    }

    /// Another language from `translations`: still filled in by PeekTran.
    public mutating func chooseTranslation(_ url: URL) {
        guard translations.contains(where: { $0.url == url }) else { return }
        translation = Pick(url: url, isAutomatic: true)
    }

    public mutating func swap() {
        (original, translation) = (translation, original)
        translations = []
        notFound = notFound?.other
    }
}
