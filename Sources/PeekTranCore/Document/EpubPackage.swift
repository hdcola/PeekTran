import Foundation

/// An EPUB book (`.epub`) read for translation and written back by changing its XHTML, not by
/// converting it. An EPUB is a ZIP with `META-INF/container.xml` pointing at a package file (OPF),
/// whose manifest lists the content documents and whose spine gives the reading order.
///
/// What is translated: the text of every XHTML content document in the manifest (chapters, and the
/// navigation document), and the labels of an EPUB 2 table of contents (`toc.ncx`). Text is cut into
/// *units* like `DocxPackage` does: the text of one block (paragraph, heading, list item, table
/// cell …) up to the next thing that is not plain text (a line break, a picture, inline code, …).
/// The translation goes into the first text node of the unit and the other text nodes of the unit
/// are emptied, so a sentence that had an emphasised word keeps the formatting of its first piece
/// only. A sentence with links is asked whole as `See [the page](link-1) for details.`, as for Word.
///
/// Not translated: the book's metadata (title, author), `<pre>` blocks, inline code, `<head>`
/// (the XHTML `<title>`), scripts, SVG and MathML, and the text inside pictures. Every ZIP entry that
/// was not changed (pictures, fonts, styles, the `mimetype` entry first and uncompressed) is copied
/// byte for byte, so chapters, cover, images and fonts stay as they are.
///
/// DRM: a book whose `META-INF/encryption.xml` names anything but font obfuscation, that has
/// `rights.xml` / `sinf.xml`, or whose ZIP entries are encrypted, is refused with `.encryptedEpub`.
public final class EpubPackage: @unchecked Sendable {
    public static let maximumFileBytes = 100 * 1024 * 1024
    private static let fontObfuscation: Set<String> = ["http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#RC"]

    public let segments: [DocumentSegment]
    private let archive: ZipArchive
    private let parts: [Part]
    private let locations: [(part: Int, owner: Int, unit: Int)]
    private let unitCounts: [Int]

    struct Part {
        enum Kind { case xhtml, ncx }
        let name: String
        let kind: Kind
    }

    enum Piece {
        case text([XMLNode])
        case link([XMLNode])
    }

    struct Unit {
        var pieces: [Piece]
        var isLinked: Bool
        var lead: String
        var core: String
        var trail: String

        var atoms: [XMLNode] {
            pieces.flatMap { piece -> [XMLNode] in
                switch piece { case .text(let atoms), .link(let atoms): return atoms }
            }
        }
    }

    /// A block element and the units of the text it holds itself (not of the blocks inside it).
    struct Owner {
        let element: XMLElement
        var units: [Unit] = []
        /// No block element inside: the whole of the element is its own text.
        var isLeaf = true
    }

    // MARK: - Reading

    public static func open(_ url: URL) throws -> EpubPackage {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size > maximumFileBytes { throw DocumentError.tooLarge(maximumFileBytes / 1024 / 1024) }
        let archive: ZipArchive
        do { archive = try ZipArchive(url: url) } catch ZipArchive.Problem.unsafe { throw DocumentError.unsafeEpub } catch ZipArchive.Problem.encrypted {
            throw DocumentError.encryptedEpub
        } catch { throw DocumentError.notAnEpubFile }
        try checkForDRM(archive)
        let parts = try contentParts(in: archive)
        var segments: [DocumentSegment] = []
        var locations: [(Int, Int, Int)] = []
        var counts: [Int] = []
        var kept: [Part] = []
        for part in parts {
            guard let data = try? archive.read(part.name), let document = try parse(data) else { counts.append(0); kept.append(part); continue }
            let owners = scan(document, kind: part.kind)
            let partIndex = kept.count
            kept.append(part)
            counts.append(owners.reduce(0) { $0 + $1.units.count })
            for (ownerIndex, owner) in owners.enumerated() {
                for (unitIndex, unit) in owner.units.enumerated() where DocumentSegment.hasTranslatableText(unit.core) {
                    segments.append(.text(unit.core, pairable: false))
                    locations.append((partIndex, ownerIndex, unitIndex))
                }
            }
        }
        return EpubPackage(archive: archive, parts: kept, segments: segments, locations: locations, unitCounts: counts)
    }

    private init(archive: ZipArchive, parts: [Part], segments: [DocumentSegment], locations: [(Int, Int, Int)], unitCounts: [Int]) {
        self.archive = archive
        self.parts = parts
        self.segments = segments
        self.locations = locations.map { (part: $0.0, owner: $0.1, unit: $0.2) }
        self.unitCounts = unitCounts
    }

    /// DRM leaves the chapters encrypted: there is nothing to read. Font obfuscation is not DRM
    /// (the fonts are copied untouched).
    private static func checkForDRM(_ archive: ZipArchive) throws {
        if archive.contains("META-INF/rights.xml") || archive.contains("META-INF/sinf.xml") { throw DocumentError.encryptedEpub }
        guard archive.contains("META-INF/encryption.xml") else { return }
        guard let data = try? archive.read("META-INF/encryption.xml"), let document = try? parseStrict(data) else {
            throw DocumentError.encryptedEpub
        }
        for element in allElements(document.rootElement()) where element.localName == "EncryptionMethod" {
            let algorithm = element.attribute(forName: "Algorithm")?.stringValue ?? ""
            if !fontObfuscation.contains(algorithm) { throw DocumentError.encryptedEpub }
        }
    }

    /// The content documents to translate, in reading order: the spine's XHTML first, then the
    /// other XHTML documents of the manifest (the navigation document), then the NCX.
    private static func contentParts(in archive: ZipArchive) throws -> [Part] {
        guard archive.contains("META-INF/container.xml"), let containerData = try? archive.read("META-INF/container.xml"),
              let container = try? parseStrict(containerData) else { throw DocumentError.notAnEpubFile }
        guard let rootfile = allElements(container.rootElement()).first(where: { $0.localName == "rootfile" }),
              let opfPath = rootfile.attribute(forName: "full-path")?.stringValue,
              let opfName = normalized(opfPath, relativeTo: ""), archive.contains(opfName),
              let opfData = try? archive.read(opfName), let opf = try? parseStrict(opfData) else { throw DocumentError.notAnEpubFile }
        let base = (opfName as NSString).deletingLastPathComponent

        struct Item { let id: String; let name: String; let type: String }
        var items: [Item] = []
        var spine: [String] = []
        var ncxID: String?
        for element in allElements(opf.rootElement()) {
            switch element.localName ?? "" {
            case "item":
                guard let id = element.attribute(forName: "id")?.stringValue, let href = element.attribute(forName: "href")?.stringValue,
                      let name = normalized(href, relativeTo: base), archive.contains(name) else { continue }
                let type = (element.attribute(forName: "media-type")?.stringValue ?? "").lowercased()
                items.append(Item(id: id, name: name, type: type))
            case "spine":
                ncxID = element.attribute(forName: "toc")?.stringValue
            case "itemref":
                if let idref = element.attribute(forName: "idref")?.stringValue { spine.append(idref) }
            default: break
            }
        }
        let isXHTML: (Item) -> Bool = { $0.type == "application/xhtml+xml" || $0.type == "text/html" }
        var result: [Part] = []
        func add(_ part: Part) { if !result.contains(where: { $0.name == part.name }) { result.append(part) } }
        for id in spine { if let item = items.first(where: { $0.id == id }), isXHTML(item) { add(Part(name: item.name, kind: .xhtml)) } }
        guard !result.isEmpty else { throw DocumentError.notAnEpubFile }
        for item in items where isXHTML(item) { add(Part(name: item.name, kind: .xhtml)) }
        for item in items where item.type == "application/x-dtbncx+xml" || item.id == ncxID { add(Part(name: item.name, kind: .ncx)) }
        return result
    }

    /// `href` (percent-encoded, maybe with a fragment) relative to a folder of the archive, as an
    /// entry name; `nil` for a URL, or a path that leaves the archive.
    static func normalized(_ href: String, relativeTo base: String) -> String? {
        guard href.firstMatch(of: #/^[A-Za-z][A-Za-z0-9+.-]*:/#) == nil, !href.hasPrefix("/") else { return nil }
        let path = String(href.prefix { $0 != "#" && $0 != "?" })
        guard let decoded = path.removingPercentEncoding, !decoded.isEmpty else { return nil }
        var parts: [Substring] = base.isEmpty ? [] : base.split(separator: "/")
        for piece in decoded.split(separator: "/", omittingEmptySubsequences: true) {
            if piece == "." { continue }
            if piece == ".." { if parts.isEmpty { return nil }; parts.removeLast() } else { parts.append(piece) }
        }
        let name = parts.joined(separator: "/")
        return ZipArchive.isSafe(name) ? name : nil
    }

    // MARK: - XML

    /// For the package files: no DTD at all.
    private static func parseStrict(_ data: Data) throws -> XMLDocument {
        let head = String(decoding: data.prefix(4096), as: UTF8.self)
        if head.contains("<!DOCTYPE") || head.contains("<!ENTITY") { throw DocumentError.unsafeEpub }
        return try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
    }

    /// A content document. XHTML 1.1 books (EPUB 2) have a DOCTYPE and use `&nbsp;`; the DTD is never
    /// loaded, so the common named entities are written as numbers first. Entity *declarations* are
    /// refused (entity tricks). A document that does not parse is left as it is (nil).
    private static func parse(_ data: Data) throws -> XMLDocument? {
        var text = String(decoding: data, as: UTF8.self)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        if text.contains("<!ENTITY") { throw DocumentError.unsafeEpub }
        if text.contains("&") {
            text = text.replacing(#/&([A-Za-z][A-Za-z0-9]*);/#) { match in
                guard let number = htmlEntities[String(match.output.1)] else { return String(match.output.0) }
                return "&#\(number);"
            }
        }
        // Encoding declarations other than UTF-8 are not honoured after the bytes became a String.
        text = text.replacing(#/^(\s*<\?xml[^>]*?)\s+encoding\s*=\s*["'][^"']*["']/#) { String($0.output.1) }
        return try? XMLDocument(data: Data(text.utf8), options: [.nodePreserveWhitespace, .nodePreserveCDATA, .nodeLoadExternalEntitiesNever])
    }

    private static let htmlEntities: [String: Int] = [
        "nbsp": 160, "iexcl": 161, "cent": 162, "pound": 163, "curren": 164, "yen": 165, "brvbar": 166, "sect": 167, "uml": 168,
        "copy": 169, "ordf": 170, "laquo": 171, "not": 172, "shy": 173, "reg": 174, "macr": 175, "deg": 176, "plusmn": 177,
        "sup2": 178, "sup3": 179, "acute": 180, "micro": 181, "para": 182, "middot": 183, "cedil": 184, "sup1": 185,
        "ordm": 186, "raquo": 187, "frac14": 188, "frac12": 189, "frac34": 190, "iquest": 191, "times": 215, "divide": 247,
        "Agrave": 192, "Aacute": 193, "Acirc": 194, "Atilde": 195, "Auml": 196, "Aring": 197, "AElig": 198, "Ccedil": 199,
        "Egrave": 200, "Eacute": 201, "Ecirc": 202, "Euml": 203, "Igrave": 204, "Iacute": 205, "Icirc": 206, "Iuml": 207,
        "Ntilde": 209, "Ograve": 210, "Oacute": 211, "Ocirc": 212, "Otilde": 213, "Ouml": 214, "Oslash": 216,
        "Ugrave": 217, "Uacute": 218, "Ucirc": 219, "Uuml": 220, "szlig": 223,
        "agrave": 224, "aacute": 225, "acirc": 226, "atilde": 227, "auml": 228, "aring": 229, "aelig": 230, "ccedil": 231,
        "egrave": 232, "eacute": 233, "ecirc": 234, "euml": 235, "igrave": 236, "iacute": 237, "icirc": 238, "iuml": 239,
        "ntilde": 241, "ograve": 242, "oacute": 243, "ocirc": 244, "otilde": 245, "ouml": 246, "oslash": 248,
        "ugrave": 249, "uacute": 250, "ucirc": 251, "uuml": 252, "yuml": 255,
        "ndash": 8211, "mdash": 8212, "lsquo": 8216, "rsquo": 8217, "sbquo": 8218, "ldquo": 8220, "rdquo": 8221, "bdquo": 8222,
        "dagger": 8224, "Dagger": 8225, "bull": 8226, "hellip": 8230, "permil": 8240, "prime": 8242, "Prime": 8243,
        "lsaquo": 8249, "rsaquo": 8250, "euro": 8364, "trade": 8482, "larr": 8592, "rarr": 8594, "ensp": 8194, "emsp": 8195,
        "thinsp": 8201, "zwnj": 8204, "zwj": 8205, "minus": 8722, "infin": 8734, "ne": 8800, "le": 8804, "ge": 8805,
    ]

    private static func allElements(_ root: XMLElement?) -> [XMLElement] {
        guard let root else { return [] }
        var result: [XMLElement] = []
        func walk(_ element: XMLElement) {
            result.append(element)
            for case let child as XMLElement in element.children ?? [] { walk(child) }
        }
        walk(root)
        return result
    }

    // MARK: - Units

    private static let blockNames: Set<String> = [
        "html", "body", "div", "section", "article", "aside", "header", "footer", "main", "nav", "p", "h1", "h2", "h3", "h4", "h5", "h6",
        "ul", "ol", "li", "dl", "dt", "dd", "table", "thead", "tbody", "tfoot", "tr", "td", "th", "caption", "colgroup",
        "figure", "figcaption", "blockquote", "address", "hgroup", "details", "summary", "fieldset", "legend", "form", "center",
    ]
    /// Left alone with everything inside them; text beside them is split around them.
    private static let opaqueNames: Set<String> = [
        "head", "pre", "script", "style", "svg", "math", "code", "kbd", "samp", "ruby", "rt", "rp", "audio", "video", "object",
        "iframe", "canvas", "select", "textarea", "button", "input", "img", "br", "hr", "wbr", "embed", "picture", "map", "template",
    ]

    /// The blocks of a document with the units of their own text, in a fixed order. For an NCX
    /// the `text` elements (labels) are the blocks.
    static func scan(_ document: XMLDocument, kind: Part.Kind) -> [Owner] {
        var owners: [Owner] = []
        guard let root = document.rootElement() else { return [] }
        if kind == .ncx {
            for element in allElements(root) where element.localName == "text" {
                var owner = Owner(element: element)
                owner.units = units(of: element)
                owners.append(owner)
            }
            return owners
        }
        func visit(_ element: XMLElement) {
            let index = owners.count
            owners.append(Owner(element: element))
            var nested: [XMLElement] = []
            var collector = Collector()
            walk(element, into: &collector, blocks: &nested)
            collector.boundary()
            owners[index].units = collector.chunks.flatMap(makeUnits)
            owners[index].isLeaf = nested.isEmpty
            for block in nested { visit(block) }
        }
        visit(root)
        return owners
    }

    /// The units of one element's own text.
    static func units(of element: XMLElement) -> [Unit] {
        var nested: [XMLElement] = []
        var collector = Collector()
        walk(element, into: &collector, blocks: &nested)
        collector.boundary()
        return collector.chunks.flatMap(makeUnits)
    }

    private static func makeUnits(_ chunk: [Piece]) -> [Unit] {
        let hasLink = chunk.contains { if case .link = $0 { return true } else { return false } }
        let hasText = chunk.contains { if case .text = $0 { return true } else { return false } }
        if hasLink && hasText { return [makeUnit(chunk, linked: true)] }
        return chunk.map { makeUnit([$0], linked: false) }
    }

    private static func text(of atoms: [XMLNode]) -> String { atoms.map { $0.stringValue ?? "" }.joined() }

    private static func makeUnit(_ pieces: [Piece], linked: Bool) -> Unit {
        var body = ""
        var number = 0
        for piece in pieces {
            switch piece {
            case .text(let atoms): body += text(of: atoms)
            case .link(let atoms):
                if linked { number += 1; body += "[" + text(of: atoms) + "](link-\(number))" } else { body += text(of: atoms) }
            }
        }
        let lead = String(body.prefix { $0.isWhitespace })
        let trail = lead.count == body.count ? "" : String(body.reversed().prefix { $0.isWhitespace }.reversed())
        return Unit(pieces: pieces, isLinked: linked, lead: lead, core: body.trimmingCharacters(in: .whitespacesAndNewlines), trail: trail)
    }

    private struct Collector {
        var chunks: [[Piece]] = []
        var pieces: [Piece] = []
        var atoms: [XMLNode] = []
        mutating func flush() { if !atoms.isEmpty { pieces.append(.text(atoms)); atoms = [] } }
        mutating func boundary() { flush(); if !pieces.isEmpty { chunks.append(pieces); pieces = [] } }
    }

    private static func walk(_ parent: XMLElement, into c: inout Collector, blocks: inout [XMLElement]) {
        for node in parent.children ?? [] {
            if node.kind == .text {
                c.atoms.append(node)
                continue
            }
            guard let element = node as? XMLElement else { continue }   // comments, processing instructions
            let name = (element.localName ?? "").lowercased()
            if blockNames.contains(name) {
                c.boundary()
                blocks.append(element)
            } else if opaqueNames.contains(name) {
                c.boundary()
            } else if name == "a", element.attribute(forName: "href") != nil, let link = plainLinkText(element) {
                c.flush()
                c.pieces.append(.link([link]))
            } else {
                // em, strong, span, a without a plain text, …: their text belongs to the sentence.
                var nested: [XMLElement] = []
                walk(element, into: &c, blocks: &nested)
                blocks.append(contentsOf: nested)
                if !nested.isEmpty { c.boundary() }
            }
        }
    }

    /// A link that is one stretch of text without brackets stays inside its sentence as `[text](link-n)`.
    private static func plainLinkText(_ link: XMLElement) -> XMLNode? {
        guard let children = link.children, children.count == 1, children[0].kind == .text,
              !(children[0].stringValue ?? "").contains(where: { "[]".contains($0) }) else { return nil }
        return children[0]
    }

    // MARK: - Writing

    /// The book with `translations[i]` in place of `segments[i]`'s text (missing: unchanged), or, with
    /// `bilingual`, with every translated block followed by a copy of itself that holds the translation
    /// (a table cell keeps it under the original, in the same cell). The original text is not changed then.
    public func render(translations: [Int: String], bilingual: Bool = false) throws -> Data {
        var byPart: [Int: [Int: [Int: String]]] = [:]
        for (index, text) in translations {
            guard locations.indices.contains(index) else { continue }
            let at = locations[index]
            byPart[at.part, default: [:]][at.owner, default: [:]][at.unit] = text
        }
        var changed: [String: Data] = [:]
        for (partIndex, byOwner) in byPart {
            let part = parts[partIndex]
            guard let data = try? archive.read(part.name), let document = try Self.parse(data) else { throw DocumentError.cannotBuildEpub }
            let owners = Self.scan(document, kind: part.kind)
            guard owners.reduce(0, { $0 + $1.units.count }) == unitCounts[partIndex] else { throw DocumentError.cannotBuildEpub }
            for (ownerIndex, translated) in byOwner.sorted(by: { $0.key > $1.key }) {
                let owner = owners[ownerIndex]
                // The table of contents (nav and NCX) keeps the original labels in the bilingual book.
                if bilingual && part.kind == .ncx { continue }
                if bilingual && part.kind == .xhtml {
                    try Self.addTranslatedCopy(of: owner, translations: translated)
                } else {
                    for (unitIndex, text) in translated { Self.apply(text, to: owner.units[unitIndex]) }
                }
            }
            changed[part.name] = Self.serialize(document)
        }
        do { return try archive.replacing(changed) } catch { throw DocumentError.cannotBuildEpub }
    }

    private static func serialize(_ document: XMLDocument) -> Data {
        document.characterEncoding = "UTF-8"
        // An empty element written `<div/>` is read as an open tag by HTML-minded readers: keep
        // `<div></div>` for everything that is not a void element.
        let voids: Set<String> = ["br", "hr", "img", "input", "meta", "link", "col", "area", "base", "embed", "param", "source", "track", "wbr"]
        for element in allElements(document.rootElement())
        where (element.children ?? []).isEmpty && !voids.contains((element.localName ?? "").lowercased())
            && element.uri == "http://www.w3.org/1999/xhtml" {
            element.addChild(XMLNode.text(withStringValue: "") as! XMLNode)
        }
        return document.xmlData(options: [.nodePreserveWhitespace])
    }

    /// After a block that has a translation, a copy with the translation in place of the text. Not
    /// done for the navigation document, for a block that holds other blocks, and where the
    /// translation is the original. In a table cell the copy's content goes under the original, in the cell.
    private static func addTranslatedCopy(of owner: Owner, translations: [Int: String]) throws {
        var mine: [Int: String] = [:]
        for (offset, unit) in owner.units.enumerated() {
            guard let text = translations[offset] else { continue }
            if text.trimmingCharacters(in: .whitespacesAndNewlines) != unit.core { mine[offset] = text }
        }
        let element = owner.element
        guard !mine.isEmpty, owner.isLeaf, !hasAncestor(element, named: "nav"),
              let copy = element.copy() as? XMLElement else { return }
        let copyUnits = units(of: copy)
        guard copyUnits.count == owner.units.count else { throw DocumentError.cannotBuildEpub }
        for (offset, text) in mine { apply(text, to: copyUnits[offset]) }
        for node in allElements(copy) {
            for name in ["id", "xml:id", "name"] where node.attribute(forName: name) != nil { node.removeAttribute(forName: name) }
        }
        let name = (element.localName ?? "").lowercased()
        // Where a sibling copy would break the markup or the counting (a second cell, a second caption,
        // a second list number), the translation goes inside the same element, under the original.
        if ["td", "th", "li", "figcaption", "caption", "summary", "legend"].contains(name) {
            element.addChild(XMLElement(name: "br"))
            for node in copy.children ?? [] { node.detach(); element.addChild(node) }
        } else if let parent = element.parent as? XMLElement {
            parent.insertChild(copy, at: element.index + 1)
        }
    }

    private static func hasAncestor(_ element: XMLElement, named name: String) -> Bool {
        var node = element.parent
        while let current = node as? XMLElement {
            if (current.localName ?? "").lowercased() == name { return true }
            node = current.parent
        }
        return false
    }

    private static func apply(_ translation: String, to unit: Unit) {
        applyText(translation, to: unit)
        removeEmptiedInlineElements(of: unit)
    }

    /// `<em>old captain</em>` whose text went into the first text node of the sentence is left as
    /// `<em></em>`: dropped, unless it has attributes (an `id` may be a link target).
    private static func removeEmptiedInlineElements(of unit: Unit) {
        for atom in unit.atoms where (atom.stringValue ?? "").isEmpty {
            var node = atom.parent
            while let element = node as? XMLElement, element.attributes?.isEmpty ?? true,
                  (element.children ?? []).allSatisfy({ $0.kind == .text && ($0.stringValue ?? "").isEmpty }),
                  let parent = element.parent as? XMLElement, !blockNames.contains((element.localName ?? "").lowercased()) {
                element.detach()
                node = parent
            }
        }
    }

    private static func applyText(_ translation: String, to unit: Unit) {
        // XML 1.0 has no room for most control characters.
        let clean = String(String.UnicodeScalarView(translation.unicodeScalars.filter {
            $0.value >= 0x20 || $0 == "\t" || $0 == "\n" || $0 == "\r"
        }))
        guard unit.isLinked else {
            if let first = unit.atoms.first { first.stringValue = unit.lead + clean + unit.trail }
            for atom in unit.atoms.dropFirst() { atom.stringValue = "" }
            return
        }
        // "参见[项目页面](link-1)了解详情。" → text, link 1's text, text.
        let marker = #/\[([^\[\]]*)\]\(link-(\d+)\)/#
        var texts: [String] = [], linkTexts: [Int: String] = [:], order: [Int] = []
        var rest = Substring(clean)
        while let match = rest.firstMatch(of: marker) {
            texts.append(String(rest[rest.startIndex..<match.range.lowerBound]))
            let number = Int(match.output.2) ?? 0
            linkTexts[number] = String(match.output.1)
            order.append(number)
            rest = rest[match.range.upperBound...]
        }
        texts.append(String(rest))
        let linkCount = unit.pieces.filter { if case .link = $0 { return true } else { return false } }.count
        guard Set(order) == Set(1...linkCount), order.count == linkCount else {
            // The backend lost a link: the sentence goes into its first text, the links keep what they had.
            let plain = clean.replacing(marker) { String($0.output.1) }
            if let first = unit.pieces.compactMap({ piece -> XMLNode? in if case .text(let a) = piece { return a.first } else { return nil } }).first {
                for piece in unit.pieces { if case .text(let atoms) = piece { for atom in atoms { atom.stringValue = "" } } }
                first.stringValue = unit.lead + plain + unit.trail
            }
            return
        }
        // The n-th text of the answer goes where the n-th stretch of text was (gap n = after n links);
        // words that would land where there was no text join the nearest stretch.
        var gapOfPiece: [Int] = []
        var links = 0
        for piece in unit.pieces {
            switch piece {
            case .link: links += 1
            case .text: gapOfPiece.append(links)
            }
        }
        var placed = Array(repeating: "", count: gapOfPiece.count)
        for (gap, value) in texts.enumerated() where !value.isEmpty {
            let target = gapOfPiece.firstIndex(of: gap) ?? gapOfPiece.lastIndex { $0 < gap } ?? 0
            placed[target] += value
        }
        placed[0] = unit.lead + placed[0]
        placed[placed.count - 1] += unit.trail
        var textIndex = 0, linkNumber = 0
        for piece in unit.pieces {
            switch piece {
            case .text(let atoms):
                atoms[0].stringValue = placed[textIndex]
                for atom in atoms.dropFirst() { atom.stringValue = "" }
                textIndex += 1
            case .link(let atoms):
                linkNumber += 1
                atoms[0].stringValue = linkTexts[linkNumber] ?? ""
                for atom in atoms.dropFirst() { atom.stringValue = "" }
            }
        }
    }
}
