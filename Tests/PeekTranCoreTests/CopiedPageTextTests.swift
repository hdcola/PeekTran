import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import PeekTranCore

/// A page that is not translated keeps its text. The fixture has the kind of font Quartz cannot redraw without losing it: an
/// OpenType subset with no `ToUnicode` map, whose `cmap` lists the raw character codes beside the real characters (The
/// Economist's fonts are built so). Drawn into a new PDF context, "Hello World" comes out as U+0001, U+0002, …
private enum SubsetFontPDF {
    private static let letters = Array("Helo Wrd")   // character codes 1…8
    /// Standard CFF string ids of those glyph names.
    private static let stringIDs: [UInt16] = [41, 70, 77, 80, 1, 56, 83, 69]

    private static func bytes(_ value: Int, _ count: Int) -> [UInt8] {
        (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * (count - 1 - $0))) }
    }

    private static func index(_ items: [[UInt8]]) -> [UInt8] {
        guard !items.isEmpty else { return [0, 0] }
        var offsets = [1]
        for item in items { offsets.append(offsets.last! + item.count) }
        return bytes(items.count, 2) + [2] + offsets.flatMap { bytes($0, 2) } + items.flatMap { $0 }
    }

    /// A CFF font with a box for every glyph.
    private static func cff() -> [UInt8] {
        func dictNumber(_ v: Int) -> [UInt8] { [29] + bytes(v, 4) }
        func number(_ v: Int) -> [UInt8] { [28] + bytes(v, 2) }
        // width; x y rmoveto; dx hlineto; dy vlineto; dx hlineto; endchar
        let box: [UInt8] = number(600) + number(50) + number(0) + [21] + number(500) + [6] + number(700) + [7] + number(-500) + [6, 14]
        let glyphs = index([[14]] + stringIDs.map { _ in box })
        let charset: [UInt8] = [0] + stringIDs.flatMap { bytes(Int($0), 2) }
        let privateDictionary = dictNumber(600) + [20] + dictNumber(0) + [21]
        let header: [UInt8] = [1, 0, 4, 2]
        let name = index([Array("ABCDEF+Madeup-Light".utf8)])
        func top(_ charsetAt: Int, _ glyphsAt: Int, _ privateAt: Int) -> [UInt8] {
            var d = [0, -200, 600, 800].flatMap(dictNumber) + [5]
            d += dictNumber(charsetAt) + [15] + dictNumber(glyphsAt) + [17]
            d += dictNumber(privateDictionary.count) + dictNumber(privateAt) + [18]
            return d
        }
        let start = header.count + name.count + index([top(0, 0, 0)]).count + 4
        let dictionary = index([top(start, start + charset.count, start + charset.count + glyphs.count)])
        return header + name + dictionary + [0, 0, 0, 0] + charset + glyphs + privateDictionary
    }

    /// The font wrapped as OpenType, with the two tables such subsets have.
    private static func openType() -> [UInt8] {
        var map: [Int: Int] = [:]
        for (i, letter) in letters.enumerated() { map[Int(letter.asciiValue!)] = i + 1; map[i + 1] = i + 1 }
        let segments = map.sorted { $0.key < $1.key } + [(key: 0xFFFF, value: 0)]
        let codes = segments.flatMap { bytes($0.key, 2) }
        var format4 = bytes(segments.count * 2, 2) + [0, 0, 0, 0, 0, 0] + codes + [0, 0] + codes
        format4 += segments.flatMap { bytes(($0.value - $0.key) & 0xFFFF, 2) }
        format4 += segments.flatMap { _ in [UInt8(0), 0] }
        let cmap = [0, 0, 0, 1, 0, 0, 0, 3, 0, 0, 0, 12] + bytes(4, 2) + bytes(6 + format4.count, 2) + [0, 0] + format4
        let tables: [(String, [UInt8])] = [("CFF ", cff()), ("cmap", cmap)]
        var offset = 12 + 16 * tables.count
        var directory: [UInt8] = [], body: [UInt8] = []
        for (tag, table) in tables {
            directory += Array(tag.utf8) + [0, 0, 0, 0] + bytes(offset + body.count, 4) + bytes(table.count, 4)
            body += table + [UInt8](repeating: 0, count: (4 - table.count % 4) % 4)
        }
        return Array("OTTO".utf8) + bytes(tables.count, 2) + [0, 32, 0, 1, 0, 0] + directory + body
    }

    /// Three pages that say "Hello World" (the third "Hello World Hello"); the resources and page size are inherited from the
    /// page tree. Page 2 links to page 1 by a named destination and to page 3.
    static func make(outline: Bool = false) throws -> URL {
        let font = openType().map { String(format: "%02X", $0) }.joined() + ">"
        func stream(_ dictionary: String, _ content: String) -> String { "<< \(dictionary) /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream" }
        let hello = "01020303040506040703" + "08"
        let texts = [hello, hello, hello + "05" + "0102030304"]
        var objects = [
            "<< /Type /Catalog /Pages 2 0 R /Dests << /start [3 0 R /Fit] /second [4 0 R /Fit] >>\(outline ? " /Outlines 14 0 R" : "") >>",
            "<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R] /Count 3 /MediaBox [0 0 612 792] /Resources << /Font << /F1 9 0 R >> >> >>",
            "<< /Type /Page /Parent 2 0 R /Contents 6 0 R >>",
            "<< /Type /Page /Parent 2 0 R /Contents 7 0 R /Annots [12 0 R 13 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /Contents 8 0 R >>",
        ]
        objects += texts.map { stream("", "BT /F1 24 Tf 60 700 Td <\($0)> Tj ET") }
        objects += [
            "<< /Type /Font /Subtype /Type1 /BaseFont /ABCDEF+Madeup-Light /FirstChar 1 /LastChar 8 /Widths [600 600 600 600 600 600 600 600] "
                + "/Encoding << /Differences [1 /H /e /l /o /space /W /r /d] >> /FontDescriptor 10 0 R >>",
            "<< /Type /FontDescriptor /FontName /ABCDEF+Madeup-Light /Flags 4 /FontBBox [0 -200 600 800] /ItalicAngle 0 "
                + "/Ascent 800 /Descent -200 /CapHeight 700 /StemV 80 /FontFile3 11 0 R >>",
            stream("/Subtype /OpenType /Filter /ASCIIHexDecode", font),
            "<< /Type /Annot /Subtype /Link /Rect [60 600 200 620] /Dest /start >>",
            "<< /Type /Annot /Subtype /Link /Rect [60 560 200 580] /A << /S /GoTo /D [5 0 R /Fit] >> >>",
        ]
        if outline {
            objects += [
                "<< /Type /Outlines /First 15 0 R /Last 18 0 R /Count 3 >>",
                "<< /Title (One) /Parent 14 0 R /Next 18 0 R /First 16 0 R /Last 16 0 R /Count 1 /Dest [3 0 R /XYZ 0 792 0] >>",
                "<< /Title (Two) /Parent 15 0 R /First 17 0 R /Last 17 0 R /Count -1 /Dest /second >>",
                "<< /Title (Three) /Parent 16 0 R /A << /S /GoTo /D [5 0 R /Fit] >> >>",
                "<< /Title (Last) /Parent 14 0 R /Prev 15 0 R /Dest [5 0 R /FitH 700] >>",
            ]
        }
        var text = "%PDF-1.6\n"
        var offsets: [Int] = []
        for (i, object) in objects.enumerated() {
            offsets.append(text.utf8.count)
            text += "\(i + 1) 0 obj\n\(object)\nendobj\n"
        }
        let table = text.utf8.count
        text += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n" + offsets.map { String(format: "%010d 00000 n \n", $0) }.joined()
        text += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(table)\n%%EOF\n"
        let url = LayoutFixtures.tempURL("subset.pdf")
        try Data(text.utf8).write(to: url)
        return url
    }
}

/// One at a time: a render holds its thread, and several waiting on the renderer's lock starve the timing tests.
@Suite(.serialized) struct CopiedPageTests {
    private func kept(_ number: Int) -> LayoutPageInput {
        LayoutPageInput(pageNumber: number, box: .zero, lines: [], blocks: [], translations: [:])
    }

    private func text(_ document: PDFDocument, _ index: Int) -> String { document.page(at: index)?.string ?? "" }

    @Test func pagesThatAreNotTranslatedKeepTheirText() throws {
        let url = try SubsetFontPDF.make()
        let source = try #require(PDFDocument(url: url))
        #expect(text(source, 0) == "Hello World")
        let out = try PDFLayoutRenderer.render(source: url, pages: [kept(1), kept(2), kept(3)])
        let result = try #require(PDFDocument(data: out.data))
        #expect(result.pageCount == 3)
        for index in 0..<3 { #expect(text(result, index) == text(source, index), "page \(index + 1)") }
        #expect(result.page(at: 0)?.bounds(for: .cropBox).size == CGSize(width: 612, height: 792))
    }

    @Test func linksOfACopiedPageFollowThePagesThatAreInTheOutput() throws {
        let url = try SubsetFontPDF.make()
        let out = try PDFLayoutRenderer.render(source: url, pages: [kept(1), kept(2)])
        #expect(out.pages[1].annotationsCopied == 1 && out.pages[1].annotationsDropped == 1)
        let result = try #require(PDFDocument(data: out.data))
        let links = try #require(result.page(at: 1)).annotations
        #expect(links.count == 1)
        let target = links.first.flatMap { $0.destination ?? ($0.action as? PDFActionGoTo)?.destination }?.page
        #expect(target.map { result.index(for: $0) } == 0)
    }

    @Test func copiedPagesBesideATranslatedOneKeepTheirTextAndLinkToIt() throws {
        let url = try SubsetFontPDF.make()
        let source = try #require(PDFDocument(url: url))
        let page = try #require(source.page(at: 0))
        let lines = PDFLayoutExtractor.lines(of: page)
        let input = LayoutPageInput(pageNumber: 1, box: page.bounds(for: .cropBox), lines: lines,
                                    blocks: [LayoutBlock(id: "b1", role: .body, lineIDs: lines.map(\.id))], translations: ["b1": "你好"])
        let out = try PDFLayoutRenderer.render(source: url, pages: [input, kept(2), kept(3)])
        #expect(out.pages[0].status == .translated)
        let result = try #require(PDFDocument(data: out.data))
        #expect(text(result, 0).contains("你好"))
        for index in 1..<3 { #expect(text(result, index) == text(source, index), "page \(index + 1)") }
        let targets = try #require(result.page(at: 1)).annotations
            .compactMap { ($0.destination ?? ($0.action as? PDFActionGoTo)?.destination)?.page }.map { result.index(for: $0) }
        #expect(targets.sorted() == [0, 2])
    }

    // MARK: - Bookmarks

    private struct Entry: Equatable {
        var depth: Int
        var title: String
        var page: Int
        var open: Bool
    }

    private func entries(_ document: PDFDocument) -> [Entry] {
        var found: [Entry] = []
        func walk(_ node: PDFOutline, _ depth: Int) {
            for index in 0..<node.numberOfChildren {
                guard let child = node.child(at: index) else { continue }
                let page = (child.destination ?? (child.action as? PDFActionGoTo)?.destination)?.page
                found.append(Entry(depth: depth, title: child.label ?? "", page: page.map { document.index(for: $0) + 1 } ?? 0, open: child.isOpen))
                walk(child, depth + 1)
            }
        }
        if let root = document.outlineRoot { walk(root, 0) }
        return found
    }

    /// Three pages and the outline: "One" (page 1, open) holding "Two" (page 2, by name) holding "Three" (page 3); then "Last" (page 3).
    private func outlined() throws -> URL {
        let url = try SubsetFontPDF.make(outline: true)
        let source = try #require(PDFDocument(url: url))
        #expect(entries(source) == [Entry(depth: 0, title: "One", page: 1, open: true), Entry(depth: 1, title: "Two", page: 2, open: false),
                                    Entry(depth: 2, title: "Three", page: 3, open: false), Entry(depth: 0, title: "Last", page: 3, open: false)])
        return url
    }

    @Test func bookmarksKeepTheirLevelsAndPages() throws {
        let url = try outlined()
        let out = try PDFLayoutRenderer.render(source: url, pages: [kept(1), kept(2), kept(3)])
        let source = try #require(PDFDocument(url: url)), result = try #require(PDFDocument(data: out.data))
        #expect(entries(result) == entries(source))
    }

    @Test func onlyBookmarksThatLeadIntoTheOutputStay() throws {
        let url = try outlined()
        let first = try #require(PDFDocument(data: try PDFLayoutRenderer.render(source: url, pages: [kept(1), kept(2)]).data))
        #expect(entries(first) == [Entry(depth: 0, title: "One", page: 1, open: true), Entry(depth: 1, title: "Two", page: 2, open: false)])
        // A heading whose own page is left out leads to the first entry under it.
        let last = try #require(PDFDocument(data: try PDFLayoutRenderer.render(source: url, pages: [kept(3)]).data))
        #expect(entries(last).map(\.title) == ["One", "Two", "Three", "Last"])
        #expect(entries(last).map(\.page) == [1, 1, 1, 1])
    }

    @Test func bookmarksStayWhenEveryPageIsTranslated() throws {
        let url = try outlined()
        let source = try #require(PDFDocument(url: url))
        let page = try #require(source.page(at: 0))
        let lines = PDFLayoutExtractor.lines(of: page)
        let input = LayoutPageInput(pageNumber: 1, box: page.bounds(for: .cropBox), lines: lines,
                                    blocks: [LayoutBlock(id: "b1", role: .body, lineIDs: lines.map(\.id))], translations: ["b1": "你好"])
        let out = try PDFLayoutRenderer.render(source: url, pages: [input])
        #expect(out.pages[0].status == .translated)
        let result = try #require(PDFDocument(data: out.data))
        #expect(entries(result).map(\.title) == ["One"] && entries(result).map(\.page) == [1])
        #expect(result.page(at: 0)?.string?.contains("你好") == true)
    }
}
