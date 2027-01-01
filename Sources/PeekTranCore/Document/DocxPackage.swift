import Foundation

/// A Word document (`.docx`) read for translation and written back by changing
/// its OOXML, not by converting it (`NSAttributedString` loses too much).
///
/// What is translated: the paragraphs of the body, tables, text boxes, headers,
/// footers, footnotes and endnotes. A paragraph is cut into *units*: the text of
/// neighbouring runs up to the next thing that is not plain text (a tab, a line
/// break, a picture, a field, a footnote mark, a hyperlink's start or end). Each
/// unit is one request. The translation goes into the first text element of the
/// unit and the other text elements of the unit are emptied, so a sentence that
/// had a bold word keeps the formatting of its first run only. Hyperlinks,
/// fields, pictures, tabs, bookmarks, styles, numbering, tables, headers and
/// everything else are not touched, and the entries of the ZIP that were not
/// changed are copied byte for byte.
///
/// Not translated: comments, tracked deletions, text in fields' instructions,
/// text in SmartArt, charts, shapes other than text boxes, document properties
/// and the table of contents' page numbers.
public final class DocxPackage: @unchecked Sendable {
    public static let maximumFileBytes = 50 * 1024 * 1024
    static let wordNamespace = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    private static let translatedParts: [String: String] = [
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml": "document",
        "application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml": "header",
        "application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml": "footer",
        "application/vnd.openxmlformats-officedocument.wordprocessingml.footnotes+xml": "footnotes",
        "application/vnd.openxmlformats-officedocument.wordprocessingml.endnotes+xml": "endnotes",
    ]

    /// One text segment per unit that has text to translate, in the order of `partNames`.
    public let segments: [DocumentSegment]
    private let archive: ZipArchive
    private let partNames: [String]
    private let locations: [(part: Int, unit: Int)]
    private let unitCounts: [Int]

    enum Piece {
        case text([XMLElement])
        /// The text of a hyperlink that is one run of plain text.
        case link([XMLElement])
    }

    /// What is translated in one request. A plain unit is the text of neighbouring runs. A unit
    /// with hyperlinks in it (`isLinked`) is asked as a sentence with the links written
    /// `[link text](link-1)`, so the backend sees the whole sentence and keeps the links where
    /// they belong in its word order; the link text goes back into its own hyperlink.
    struct Unit {
        var pieces: [Piece]
        var isLinked: Bool
        var lead: String
        var core: String
        var trail: String

        var atoms: [XMLElement] {
            pieces.flatMap { piece -> [XMLElement] in
                switch piece { case .text(let atoms), .link(let atoms): return atoms }
            }
        }
    }

    // MARK: - Reading

    public static func open(_ url: URL) throws -> DocxPackage {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size > maximumFileBytes { throw DocumentError.tooLarge(maximumFileBytes / 1024 / 1024) }
        let archive: ZipArchive
        do { archive = try ZipArchive(url: url) } catch ZipArchive.Problem.unsafe { throw DocumentError.unsafeDocument } catch ZipArchive.Problem.encrypted {
            throw DocumentError.encryptedWordFile
        } catch ZipArchive.Problem.notZip {
            // A password-protected Word file (and a legacy .doc) is an OLE container, not a ZIP.
            let head = (try? FileHandle(forReadingFrom: url).read(upToCount: 4)) ?? Data()
            throw head == Data([0xD0, 0xCF, 0x11, 0xE0]) ? DocumentError.encryptedWordFile : DocumentError.notAWordFile
        } catch { throw DocumentError.notAWordFile }
        let names = try partNames(in: archive)
        var segments: [DocumentSegment] = []
        var locations: [(Int, Int)] = []
        var counts: [Int] = []
        for (partIndex, name) in names.enumerated() {
            let document = try parse(try read(name, from: archive))
            let units = scan(document)
            counts.append(units.count)
            for (unitIndex, unit) in units.enumerated() where DocumentSegment.hasTranslatableText(unit.core) {
                segments.append(.text(unit.core, pairable: false))
                locations.append((partIndex, unitIndex))
            }
        }
        return DocxPackage(archive: archive, partNames: names, segments: segments, locations: locations, unitCounts: counts)
    }

    private init(archive: ZipArchive, partNames: [String], segments: [DocumentSegment], locations: [(Int, Int)], unitCounts: [Int]) {
        self.archive = archive
        self.partNames = partNames
        self.segments = segments
        self.locations = locations.map { (part: $0.0, unit: $0.1) }
        self.unitCounts = unitCounts
    }

    /// The parts to translate, found through `[Content_Types].xml`, in a fixed order.
    private static func partNames(in archive: ZipArchive) throws -> [String] {
        let contentTypes = try parse(try read("[Content_Types].xml", from: archive))
        var found: [(kind: Int, name: String)] = []
        let order = ["document", "header", "footer", "footnotes", "endnotes"]
        for element in allElements(contentTypes.rootElement()) where element.localName == "Override" {
            guard let type = element.attribute(forName: "ContentType")?.stringValue, let kind = translatedParts[type],
                  var part = element.attribute(forName: "PartName")?.stringValue else { continue }
            if part.hasPrefix("/") { part.removeFirst() }
            // Only plain `word/…xml` names that the archive really has.
            guard part.hasPrefix("word/"), part.hasSuffix(".xml"), ZipArchive.isSafe(part), archive.contains(part) else { continue }
            found.append((order.firstIndex(of: kind)!, part))
        }
        guard found.contains(where: { $0.kind == 0 }) else { throw DocumentError.notAWordFile }
        var names: [String] = []
        for part in found.sorted(by: { ($0.kind, $0.name) < ($1.kind, $1.name) }) where !names.contains(part.name) { names.append(part.name) }
        return names
    }

    private static func read(_ name: String, from archive: ZipArchive) throws -> Data {
        do { return try archive.read(name) } catch { throw DocumentError.notAWordFile }
    }

    /// Word writes no DTD; one in a file is refused (entity tricks), as is anything that does not parse.
    private static func parse(_ data: Data) throws -> XMLDocument {
        let head = String(decoding: data.prefix(4096), as: UTF8.self)
        if head.contains("<!DOCTYPE") || head.contains("<!ENTITY") || String(decoding: data, as: UTF8.self).contains("<!ENTITY") {
            throw DocumentError.unsafeDocument
        }
        do {
            return try XMLDocument(data: data, options: [.nodePreserveWhitespace, .nodePreserveCDATA, .nodePreserveNamespaceOrder, .nodePreserveAttributeOrder])
        } catch { throw DocumentError.notAWordFile }
    }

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

    private static func isWord(_ element: XMLElement, _ name: String) -> Bool {
        element.localName == name && element.uri == wordNamespace
    }

    /// Every paragraph's units, paragraphs in document order (a paragraph in a text box comes
    /// after the one that holds the box).
    static func scan(_ document: XMLDocument) -> [Unit] {
        scanParagraphs(document).flatMap(\.units)
    }

    /// `scan`, kept per paragraph (the bilingual layout copies whole paragraphs).
    static func scanParagraphs(_ document: XMLDocument) -> [(paragraph: XMLElement, units: [Unit])] {
        allElements(document.rootElement()).filter { isWord($0, "p") }.map { ($0, units(of: $0)) }
    }

    /// The units of one paragraph (not those of paragraphs in its text boxes).
    static func units(of paragraph: XMLElement) -> [Unit] {
        var units: [Unit] = []
        for chunk in chunks(of: paragraph) {
            let hasLink = chunk.contains { if case .link = $0 { return true } else { return false } }
            let hasText = chunk.contains { if case .text = $0 { return true } else { return false } }
            if hasLink && hasText {
                units.append(makeUnit(chunk, linked: true))
            } else {
                for piece in chunk { units.append(makeUnit([piece], linked: false)) }
            }
        }
        return units
    }

    private static func text(of atoms: [XMLElement]) -> String { atoms.map { $0.stringValue ?? "" }.joined() }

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
        var atoms: [XMLElement] = []
        mutating func flush() { if !atoms.isEmpty { pieces.append(.text(atoms)); atoms = [] } }
        mutating func boundary() { flush(); if !pieces.isEmpty { chunks.append(pieces); pieces = [] } }
    }

    /// Stretches of one paragraph that are translated together: the text of neighbouring runs and
    /// hyperlinks, up to something that is not plain text.
    private static func chunks(of paragraph: XMLElement) -> [[Piece]] {
        var collector = Collector()
        walk(paragraph, into: &collector)
        collector.boundary()
        return collector.chunks
    }

    private static func walk(_ parent: XMLElement, into c: inout Collector) {
        for case let element as XMLElement in parent.children ?? [] {
            guard element.uri == wordNamespace else { c.boundary(); continue }
            switch element.localName ?? "" {
            case "r":
                for case let part as XMLElement in element.children ?? [] {
                    switch part.localName ?? "" {
                    case "t" where part.uri == wordNamespace: c.atoms.append(part)
                    case "rPr", "lastRenderedPageBreak", "softHyphen": break
                    default: c.boundary()
                    }
                }
            case "hyperlink":
                var inner = Collector()
                walk(element, into: &inner)
                inner.boundary()
                // A link that is one stretch of text without brackets in it stays inside its sentence.
                if inner.chunks.count == 1, inner.chunks[0].count == 1, case .text(let atoms) = inner.chunks[0][0],
                   !text(of: atoms).contains(where: { "[]".contains($0) }) {
                    c.flush()
                    c.pieces.append(.link(atoms))
                } else {
                    c.boundary()
                    c.chunks.append(contentsOf: inner.chunks)
                }
            case "ins", "moveTo", "smartTag", "sdt", "sdtContent", "customXml", "dir", "bdo":
                walk(element, into: &c)
            case "pPr", "bookmarkStart", "bookmarkEnd", "proofErr", "commentRangeStart", "commentRangeEnd",
                 "permStart", "permEnd", "sdtPr", "sdtEndPr":
                break
            default:
                // fldSimple, del, moveFrom, oMath, …: left as they are, and a break in the text.
                c.boundary()
            }
        }
    }

    // MARK: - Writing

    /// The document with `translations[i]` in place of `segments[i]`'s text (missing: unchanged), or,
    /// with `bilingual`, with every translated paragraph followed by a copy of itself that holds the
    /// translation (see `addTranslatedCopies`); the original paragraphs are not changed then.
    public func render(translations: [Int: String], bilingual: Bool = false) throws -> Data {
        var byPart: [Int: [Int: String]] = [:]
        for (index, text) in translations {
            guard locations.indices.contains(index) else { continue }
            byPart[locations[index].part, default: [:]][locations[index].unit] = text
        }
        var changed: [String: Data] = [:]
        for (partIndex, units) in byPart {
            let name = partNames[partIndex]
            let document = try Self.parse(try Self.read(name, from: archive))
            if bilingual {
                let groups = Self.scanParagraphs(document)
                guard groups.reduce(0, { $0 + $1.units.count }) == unitCounts[partIndex] else { throw DocumentError.cannotBuildDocument }
                try Self.addTranslatedCopies(to: groups, translations: units)
            } else {
                let scanned = Self.scan(document)
                guard scanned.count == unitCounts[partIndex] else { throw DocumentError.cannotBuildDocument }
                for (unitIndex, text) in units { Self.apply(text, to: scanned[unitIndex]) }
            }
            changed[name] = document.xmlData(options: [.nodeCompactEmptyElement])
        }
        do { return try archive.replacing(changed) } catch { throw DocumentError.cannotBuildDocument }
    }

    // MARK: - Bilingual layout

    /// After each paragraph that has a translation, a copy of it with the translation in place of the
    /// text: same style, same table cell, same header or footnote; the original is not touched.
    /// Not copied: a paragraph whose translation is its own text (nothing to show twice), a paragraph
    /// without any translated text, and the lines of a table of contents.
    /// The copy is made safe to put in the same file (`makeSafeCopy`), so Word opens it and the
    /// numbers, bookmarks, notes and page breaks of the original are not repeated.
    private static func addTranslatedCopies(to groups: [(paragraph: XMLElement, units: [Unit])], translations: [Int: String]) throws {
        var cursor = 0
        for group in groups {
            let first = cursor
            cursor += group.units.count
            var mine: [Int: String] = [:]
            for (offset, unit) in group.units.enumerated() {
                guard let text = translations[first + offset] else { continue }
                if text.trimmingCharacters(in: .whitespacesAndNewlines) != unit.core { mine[offset] = text }
            }
            guard !mine.isEmpty, !isTableOfContents(group.paragraph),
                  let parent = group.paragraph.parent as? XMLElement,
                  let copy = group.paragraph.copy() as? XMLElement else { continue }
            parent.insertChild(copy, at: group.paragraph.index + 1)
            let copyUnits = units(of: copy)
            guard copyUnits.count == group.units.count else { throw DocumentError.cannotBuildDocument }
            for (offset, text) in mine { apply(text, to: copyUnits[offset]) }
            makeSafeCopy(copy, of: group.paragraph)
        }
    }

    private static func isTableOfContents(_ paragraph: XMLElement) -> Bool {
        let style = child(paragraph, "pPr").flatMap { child($0, "pStyle") }?.attribute(forName: "w:val")?.stringValue?.lowercased() ?? ""
        if style.hasPrefix("toc") || style.hasPrefix("tableof") { return true }
        return allElements(paragraph).contains {
            isWord($0, "instrText") && ($0.stringValue ?? "").trimmingCharacters(in: .whitespaces).uppercased().hasPrefix("TOC")
        }
    }

    private static func child(_ element: XMLElement, _ name: String) -> XMLElement? {
        element.children?.lazy.compactMap { $0 as? XMLElement }.first { isWord($0, name) }
    }

    /// What a second copy of a paragraph must not carry: things that exist once in a file (bookmarks,
    /// comment ranges, footnote and endnote marks, pictures and text boxes, revision marks, content
    /// controls, Word's paragraph ids), things that start something (a page or column break, "page
    /// break before", list numbering) and fields whose begin and end are not both in
    /// the paragraph.
    private static func makeSafeCopy(_ copy: XMLElement, of original: XMLElement) {
        let dropped: Set<String> = [
            "bookmarkStart", "bookmarkEnd", "commentRangeStart", "commentRangeEnd", "commentReference", "annotationRef",
            "permStart", "permEnd", "footnoteReference", "endnoteReference", "footnoteRef", "endnoteRef",
            "drawing", "pict", "object", "AlternateContent", "lastRenderedPageBreak", "pageBreakBefore",
            "del", "moveFrom", "moveFromRangeStart", "moveFromRangeEnd", "moveToRangeStart", "moveToRangeEnd",
            "pPrChange", "rPrChange", "sectPrChange", "numPr",
        ]
        var fieldDepth = 0, balanced = true
        for element in allElements(copy) where element !== copy {
            guard element.parent != nil else { continue }
            let name = element.localName ?? ""
            if dropped.contains(name) {
                element.detach()
            } else if name == "br", ["page", "column"].contains(element.attribute(forName: "w:type")?.stringValue ?? "") {
                element.detach()
            } else if name == "fldChar" {
                switch element.attribute(forName: "w:fldCharType")?.stringValue ?? "" {
                case "begin": fieldDepth += 1
                case "end": fieldDepth -= 1; if fieldDepth < 0 { balanced = false }
                default: break
                }
            }
        }
        if fieldDepth != 0 { balanced = false }
        for element in allElements(copy) {
            for attribute in element.attributes ?? [] where ["paraId", "textId"].contains(attribute.localName ?? "") {
                element.removeAttribute(forName: attribute.name ?? "")
            }
        }
        if !balanced {
            for element in allElements(copy) where isWord(element, "fldChar") || isWord(element, "instrText") { element.detach() }
        }
        // Revision wrappers and content controls: their content stays, the wrapper goes (ids must be unique).
        while let wrapper = allElements(copy).first(where: {
            $0 !== copy && ["ins", "moveTo", "sdt"].contains($0.localName ?? "") && $0.uri == wordNamespace && $0.parent != nil
        }) {
            let parent = wrapper.parent as! XMLElement
            if parent.localName == "rPr" || parent.localName == "pPr" { wrapper.detach(); continue }
            var content: [XMLNode] = wrapper.children ?? []
            if wrapper.localName == "sdt" {
                content = child(wrapper, "sdtContent")?.children ?? []
            }
            var index = wrapper.index
            for node in content { node.detach(); parent.insertChild(node, at: index); index += 1 }
            wrapper.detach()
        }
        // A paragraph that ends a section hands the section break to the copy (which has it already,
        // as it was copied): the translation is then the last paragraph of the section, and the next
        // section starts where it did.
        if let properties = child(original, "pPr"), let sectPr = child(properties, "sectPr") { sectPr.detach() }
        // List numbering: the copy is not a list item (its number would count twice); numId 0 also
        // cancels numbering that comes from the paragraph's style.
        let hadNumbering = child(original, "pPr").flatMap { child($0, "numPr") } != nil
        let styled = child(original, "pPr").flatMap { child($0, "pStyle") } != nil
        if hadNumbering || styled { addNoNumbering(to: copy) }
    }

    private static func addNoNumbering(to paragraph: XMLElement) {
        let properties: XMLElement
        if let existing = child(paragraph, "pPr") {
            properties = existing
        } else {
            properties = XMLElement(name: "w:pPr")
            paragraph.insertChild(properties, at: 0)
        }
        let numbering = XMLElement(name: "w:numPr")
        let level = XMLElement(name: "w:ilvl"); level.addAttribute(XMLNode.attribute(withName: "w:val", stringValue: "0") as! XMLNode)
        let number = XMLElement(name: "w:numId"); number.addAttribute(XMLNode.attribute(withName: "w:val", stringValue: "0") as! XMLNode)
        numbering.addChild(level)
        numbering.addChild(number)
        // Schema order: numPr comes after pStyle … widowControl.
        let before: Set<String> = ["pStyle", "keepNext", "keepLines", "pageBreakBefore", "framePr", "widowControl"]
        var index = 0
        for (position, node) in (properties.children ?? []).enumerated() {
            if let element = node as? XMLElement, before.contains(element.localName ?? "") { index = position + 1 }
        }
        properties.insertChild(numbering, at: index)
    }

    private static func apply(_ translation: String, to unit: Unit) {
        // XML 1.0 has no room for most control characters.
        let clean = String(String.UnicodeScalarView(translation.unicodeScalars.filter {
            $0.value >= 0x20 || $0 == "\t" || $0 == "\n" || $0 == "\r"
        }))
        guard unit.isLinked else {
            if let first = unit.atoms.first { set(unit.lead + clean + unit.trail, in: first) }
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
            // The backend lost a link: the sentence goes into its first run, the links keep what they had.
            let plain = clean.replacing(marker) { String($0.output.1) }
            if let first = unit.pieces.compactMap({ piece -> XMLElement? in if case .text(let a) = piece { return a.first } else { return nil } }).first {
                for piece in unit.pieces { if case .text(let atoms) = piece { for atom in atoms { atom.stringValue = "" } } }
                set(unit.lead + plain + unit.trail, in: first)
            }
            return
        }
        // Text pieces: the n-th text of the answer goes where the n-th stretch of text was (gap n =
        // after n links); words that would land where there was no text join the nearest stretch.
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
                set(placed[textIndex], in: atoms[0])
                for atom in atoms.dropFirst() { atom.stringValue = "" }
                textIndex += 1
            case .link(let atoms):
                linkNumber += 1
                set(linkTexts[linkNumber] ?? "", in: atoms[0])
                for atom in atoms.dropFirst() { atom.stringValue = "" }
            }
        }
    }

    private static func set(_ text: String, in atom: XMLElement) {
        atom.stringValue = text
        atom.removeAttribute(forName: "xml:space")
        if text.first?.isWhitespace == true || text.last?.isWhitespace == true {
            atom.addAttribute(XMLNode.attribute(withName: "xml:space", stringValue: "preserve") as! XMLNode)
        }
    }
}
