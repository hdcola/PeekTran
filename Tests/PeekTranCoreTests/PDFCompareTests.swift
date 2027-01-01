import Foundation
import PDFKit
import Testing
@testable import PeekTranCore

struct PDFCompareDocumentsTests {
    private func make(pages: [Int] = [2, 3]) throws -> PDFCompareDocuments {
        try #require(PDFCompareDocuments(source: JobFixture.make(pages: 4), pages: pages))
    }

    @Test func bothSidesHaveOnePageForEachChosenPageWithTheSameSize() throws {
        let c = try make()
        #expect(c.left.pageCount == 2 && c.right.pageCount == 2)
        for i in 0..<2 { #expect(c.left.page(at: i)!.bounds(for: .cropBox).size == c.right.page(at: i)!.bounds(for: .cropBox).size) }
        #expect(c.left.page(at: 0)!.string?.contains("Page 2") == true)
        #expect(c.left.page(at: 1)!.string?.contains("Page 3") == true)
        // nothing is ready: both right pages say they are waiting
        #expect(c.right.page(at: 0)!.string?.isEmpty == false)
    }

    @Test func eachStatusGetsItsOwnClearPage() throws {
        let c = try make(pages: [1, 2, 3, 4])
        let changed = c.update(statuses: [1: .working, 2: .failed("HTTP 500"), 3: .keptOriginal("qualityCheckFailed"), 4: .waiting], translated: [:])
        #expect(changed == [0, 1, 2], "page 4 is still as it was")
        let texts = (0..<4).map { c.right.page(at: $0)!.string ?? "" }
        #expect(texts[1].contains("HTTP 500"))
        #expect(texts[2].contains("Page 3"), "a page left as it was is the original, with a band on top")
        #expect(texts[2].count > CompareStatus.keptOriginal("qualityCheckFailed").title.count)
        #expect(c.right.pageCount == 4)
    }

    @Test func aTranslatedPageReplacesItsPlaceholderAndOnlyChangedPagesAreTouched() throws {
        let source = JobFixture.make(pages: 3)
        let c = try #require(PDFCompareDocuments(source: source, pages: [1, 2]))
        let document = PDFDocument(url: source)!
        let page = document.page(at: 0)!
        let lines = PDFLayoutExtractor.lines(of: page)
        let input = LayoutPageInput(pageNumber: 1, box: page.bounds(for: .cropBox), lines: lines, blocks: JobFixture.blocks(lines),
                                    translations: ["b1": "这是中文标题", "b2": "这是一段中文译文，很短。"])
        var options = LayoutRenderOptions(); options.rasterize = false
        let out = try PDFLayoutRenderer.render(source: source, pages: [input], options: options)
        let changed = c.update(statuses: [1: .translated, 2: .waiting], translated: [1: out.data])
        #expect(changed == [0])
        #expect(c.right.page(at: 0)!.string?.contains("中文") == true)
        #expect(c.update(statuses: [1: .translated, 2: .waiting], translated: [1: out.data]).isEmpty)
        // a translated status without its picture shows as working, not as an empty page
        let c2 = try #require(PDFCompareDocuments(source: source, pages: [1]))
        c2.update(statuses: [1: .translated], translated: [:])
        #expect(c2.right.page(at: 0)!.string?.contains(CompareStatus.working.title) == true)
    }

    @Test func statusTitlesSayWhyInWords() {
        #expect(CompareStatus.keptOriginal("nothingToTranslate").title.contains(CompareStatus.reasonText("nothingToTranslate")))
        #expect(CompareStatus.reasonText("somethingNew") == "somethingNew")
        #expect(CompareStatus.waiting.isDone == false && CompareStatus.failed("x").isDone)
    }
}

@MainActor
struct PDFCompareSessionTests {
    @Test func aPageCanBeSeenAsSoonAsItIsDoneAndTheRestWaits() async throws {
        let analyzer = FakePageAnalyzer()
        analyzer.behaviour = { page, _ in page == 3 ? GateError() : nil }   // page 3 fails, 1-2 go on
        let url = JobFixture.make(pages: 3)
        let root = JobFixture.root()
        let session = PDFLayoutSession(sourceURL: url, pageCount: 3, targetCode: "zh-CN", sourceCode: "en", concurrency: 1,
                                       analyzerIdentity: "vm1", translatorIdentity: "tm1") { configuration, text in
            var c = configuration; c.retryDelay = 0; c.renderOptions.rasterize = false
            let store = DocumentJobStore(root: root, identity: PDFLayoutTranslationJob.storeIdentity(documentHash: "d", configuration: c), sourceName: "j.pdf")
            return PDFLayoutTranslationJob(configuration: c, analyzer: analyzer, translator: FakePageTranslator(), store: store)
        }
        #expect(session.compareStatus(page: 1) == .waiting)
        session.start()
        for _ in 0..<400 where session.isRunning { try? await Task.sleep(nanoseconds: 25_000_000) }
        #expect(session.compareStatus(page: 1) == .translated && session.compareStatus(page: 2) == .translated)
        if case .failed = session.compareStatus(page: 3) {} else { Issue.record("page 3 should be failed, is \(session.compareStatus(page: 3))") }
        #expect(session.previews[1] != nil && session.previews[3] == nil)
        #expect(PDFDocument(data: session.previews[1]!)?.pageCount == 1)
        let documents = try #require(session.makeCompareDocuments())
        let first = documents.right.page(at: 0)!.string ?? ""
        #expect(!first.contains(CompareStatus.waiting.title) && !first.contains(CompareStatus.working.title), "page 1 is the translation, not a placeholder")
        #expect(documents.right.page(at: 2)!.string?.contains("Failed") == true || documents.right.page(at: 2)!.string?.isEmpty == false)
    }
}

private struct GateError: Error {}

struct PDFCompareSyncTests {
    @Test func aPlaceOnOneSideIsTheSamePlaceOnTheOther() throws {
        let c = try #require(PDFCompareDocuments(source: JobFixture.make(pages: 4), pages: [2, 4]))
        let onLeft = PDFDestination(page: c.left.page(at: 1)!, at: CGPoint(x: 12, y: 345))
        let onRight = try #require(c.destination(on: .right, matching: onLeft))
        #expect(c.right.index(for: onRight.page!) == 1 && onRight.point == CGPoint(x: 12, y: 345))
        let back = try #require(c.destination(on: .left, matching: onRight))
        #expect(c.left.index(for: back.page!) == 1)
        #expect(c.index(of: c.right.page(at: 0)!) == 0)
    }

    @Test func aPageReplacedOnTheRightStillMatchesItsLeftPage() throws {
        let c = try #require(PDFCompareDocuments(source: JobFixture.make(pages: 3), pages: [1, 2, 3]))
        c.update(statuses: [2: .failed("x")], translated: [:])
        let onLeft = PDFDestination(page: c.left.page(at: 2)!, at: CGPoint(x: 0, y: 0))
        #expect(c.right.index(for: try #require(c.destination(on: .right, matching: onLeft)).page!) == 2)
        #expect(c.right.pageCount == 3)
    }
}
