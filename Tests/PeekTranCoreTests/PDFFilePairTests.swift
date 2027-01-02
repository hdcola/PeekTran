import CoreText
import Foundation
import PDFKit
import Testing
@testable import PeekTranCore

/// A real Keep layout export of `source` for the chosen pages, made without a model.
private func export(_ source: URL, pages: [Int], keepOthers: Bool = false, translation: (Int) -> [String: String] = { n in
    ["b1": "第 \(n) 页的标题", "b2": "第 \(n) 页的正文，很短。"]
}) throws -> URL {
    let document = try #require(PDFDocument(url: source))
    let inputs: [LayoutPageInput] = (keepOthers ? Array(1...document.pageCount) : pages).map { number in
        let page = document.page(at: number - 1)!
        guard pages.contains(number) else { return LayoutPageInput(pageNumber: number, box: .zero, lines: [], blocks: [], translations: [:]) }
        let lines = PDFLayoutExtractor.lines(of: page)
        return LayoutPageInput(pageNumber: number, box: page.bounds(for: .cropBox), lines: lines, blocks: JobFixture.blocks(lines),
                               translations: translation(number))
    }
    var options = LayoutRenderOptions(); options.dpi = 72
    let url = LayoutFixtures.tempURL("export.pdf")
    try PDFLayoutRenderer.render(source: source, pages: inputs, options: options).data.write(to: url)
    return url
}

private func encrypted() -> URL {
    let url = LayoutFixtures.tempURL("locked.pdf")
    var box = CGRect(x: 0, y: 0, width: 200, height: 200)
    let context = CGContext(url as CFURL, mediaBox: &box, [kCGPDFContextUserPassword: "secret", kCGPDFContextOwnerPassword: "owner"] as CFDictionary)!
    context.beginPDFPage(nil); context.endPDFPage(); context.closePDF()
    return url
}

struct PDFFilePairTests {
    @Test func theSameNumberOfPagesIsPageForPage() throws {
        let source = JobFixture.make(pages: 4)
        let pair = try PDFFilePair.open(original: source, translation: export(source, pages: [2], keepOthers: true))
        let match = try pair.matchPages()
        #expect(match.pages == [1, 2, 3, 4] && match.basis == .samePageCount && !match.sizesDiffer)
    }

    @Test func aMarkedExportSaysWhichPagesItHolds() throws {
        let source = JobFixture.make(pages: 6)
        // Nothing on these pages tells them apart: only the mark can.
        let file = try export(source, pages: [2, 5], translation: { _ in ["b1": "标题", "b2": "正文。"] })
        SourcePagesMark(sourcePageCount: 6, pages: [2, 5]).write(to: file)
        let copy = LayoutFixtures.tempURL("copy.pdf")
        try FileManager.default.copyItem(at: file, to: copy)
        let match = try PDFFilePair.open(original: source, translation: copy).matchPages()
        #expect(match.pages == [2, 5] && match.basis == .recorded)
    }

    @Test func aMarkForAnotherOriginalIsNotTrusted() throws {
        let source = JobFixture.make(pages: 4)
        let file = try export(source, pages: [3])
        SourcePagesMark(sourcePageCount: 9, pages: [7]).write(to: file)
        #expect(try PDFFilePair.open(original: source, translation: file).matchPages().basis != .recorded)
    }

    @Test func anUnmarkedExportIsMatchedByWhatIsOnThePages() throws {
        let source = JobFixture.make(pages: 12)
        let match = try PDFFilePair.open(original: source, translation: export(source, pages: [3, 7, 11])).matchPages()
        #expect(match.pages == [3, 7, 11])
        #expect(match.basis == .matched)
    }

    @Test func pagesThatCannotBeToldApartAreReportedAsUncertain() throws {
        let source = JobFixture.make(pages: 1)
        let four = LayoutFixtures.tempURL("same.pdf")
        let document = PDFDocument()
        for i in 0..<4 { document.insert(PDFDocument(url: source)!.page(at: 0)!.copy() as! PDFPage, at: i) }
        #expect(document.write(to: four))
        let one = LayoutFixtures.tempURL("one.pdf")
        try FileManager.default.copyItem(at: source, to: one)
        let match = try PDFFilePair.open(original: four, translation: one).matchPages()
        #expect(match.basis == .uncertain && match.pages.count == 1)
    }

    @Test func theSavedFileIsMarked() throws {
        let file = LayoutFixtures.tempURL("marked.pdf")
        try Data("%PDF".utf8).write(to: file)
        #expect(SourcePagesMark.read(from: file) == nil)
        SourcePagesMark(sourcePageCount: 30, pages: [5, 6, 19]).write(to: file)
        #expect(SourcePagesMark.read(from: file) == SourcePagesMark(sourcePageCount: 30, pages: [5, 6, 19]))
    }

    @Test func filesThatCannotBeComparedSayWhy() throws {
        let three = JobFixture.make(pages: 3), one = JobFixture.make(pages: 1)
        let junk = LayoutFixtures.tempURL("junk.pdf")
        try Data("not a pdf".utf8).write(to: junk)
        func error(_ a: URL, _ b: URL) -> PDFPairError? {
            do { _ = try PDFFilePair.open(original: a, translation: b); return nil } catch { return error as? PDFPairError }
        }
        #expect(error(three, three) == .sameFile)
        #expect(error(one, three) == .translationLonger(translation: 3, original: 1))
        #expect(error(three, junk) == .cannotOpen(junk.lastPathComponent))
        #expect(error(three, three.appendingPathExtension("missing")) != nil)
        let locked = encrypted()
        #expect(error(locked, one) == .passwordProtected(locked.lastPathComponent))
        #expect(error(three, locked) == .passwordProtected(locked.lastPathComponent))
        #expect(error(three, one)?.errorDescription == nil)
    }

    @Test func swappedFilesAreNoticed() {
        let folder = URL(fileURLWithPath: "/tmp/none")
        let original = folder.appendingPathComponent("report.pdf"), translated = folder.appendingPathComponent("report.zh-Hans 2.pdf")
        #expect(PDFFilePair.looksSwapped(original: translated, translation: original))
        #expect(!PDFFilePair.looksSwapped(original: original, translation: translated))
    }

    @Test func alignmentKeepsOrderAndNeedsAClearWinner() {
        let clear = PDFFilePair.align([[0.9, 0.2, 0.2, 0.2], [0.2, 0.2, 0.9, 0.2]])
        #expect(clear.columns == [0, 2] && clear.certain)
        let tie = PDFFilePair.align([[0.9, 0.9, 0.1]])
        #expect(!tie.certain)
        // The best single pages would cross over: order is kept.
        #expect(PDFFilePair.align([[0.1, 0.9], [0.9, 0.1]]).columns == [0, 1])
        #expect(PDFFilePair.align([[0.1, 0.1, 0.1]]).certain == false)
    }

    @Test func thePagesBoxTextReadsBackTheSame() throws {
        for pages in [[1], [5, 6], [5, 6, 19, 20, 21, 28], [1, 2, 3]] {
            let text = PageSelection(pages: pages).text
            #expect(try PageSelection.parse(text, pageCount: 40).pages == pages)
        }
        #expect(PageSelection(pages: [5, 6, 19, 20, 21]).text == "5,6,19-21")
    }

    @Test func bothSidesShowTheMatchedPagesAndStayTogether() throws {
        let source = JobFixture.make(pages: 5)
        let file = try export(source, pages: [2, 4])
        let c = try #require(PDFCompareDocuments(original: source, translation: file, pages: [2, 4]))
        #expect(c.left.pageCount == 2 && c.right.pageCount == 2)
        #expect(c.left.page(at: 1)!.string?.contains("Page 4") == true)
        #expect(darkPixels(c.right.page(at: 0)!) > 200)
        #expect(c.update(statuses: [2: .failed("x")], translated: [:]).isEmpty, "a file is never written over")
        let onLeft = PDFDestination(page: c.left.page(at: 1)!, at: CGPoint(x: 3, y: 99))
        #expect(c.right.index(for: try #require(c.destination(on: .right, matching: onLeft)).page!) == 1)
        #expect(PDFCompareDocuments(original: source, translation: file, pages: [4, 2]) == nil)
        #expect(PDFCompareDocuments(original: source, translation: file, pages: [2]) == nil)
    }

    @MainActor @Test func aTaggedOriginalWithPagesLeftOutDoesNotCrashAccessibility() throws {
        let source = taggedSource(pages: 4)
        let two = LayoutFixtures.tempURL("two.pdf")
        let document = PDFDocument(url: taggedSource(pages: 2))!
        #expect(document.write(to: two))
        let c = try #require(PDFCompareDocuments(original: source, translation: two, pages: [2, 4]))
        let views = [c.left, c.right].map { document -> PDFView in
            let view = PDFView(frame: NSRect(x: 0, y: 0, width: 500, height: 700)); view.document = document; return view
        }
        for view in views {
            view.goToNextPage(nil)
            _ = view.documentView?.accessibilityChildren()
            _ = view.documentView?.accessibilityVisibleChildren()
        }
        #expect(darkPixels(c.left.page(at: 0)!) > 300)
    }
}
