import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import PeekTranCore

// The page job with fake analyzer and translator: no network, no model.

enum JobFixture {
    /// A PDF of `count` pages, each with a headline and two body lines that say which page they are on.
    static func make(pages count: Int) -> URL {
        let url = LayoutFixtures.tempURL("job.pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(url as CFURL, mediaBox: &box, nil)!
        for n in 1...count {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(box)
            func line(_ text: String, y: CGFloat, size: CGFloat) {
                let attributed = NSAttributedString(string: text, attributes: [
                    .font: CTFontCreateWithName("Helvetica" as CFString, size, nil),
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.1, alpha: 1),
                ])
                context.textPosition = CGPoint(x: 60, y: y)
                CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
            }
            line("Page \(n) headline text here", y: 700, size: 20)
            line("Page \(n) first body line of the text", y: 640, size: 12)
            line("Page \(n) second body line of the text", y: 625, size: 12)
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }

    static func pageNumber(in lines: [LayoutLine]) -> Int {
        lines.first.flatMap { Int($0.text.split(separator: " ")[1]) } ?? 0
    }

    static func blocks(_ lines: [LayoutLine]) -> [LayoutBlock] {
        let head = lines.filter { $0.text.contains("headline") }.map(\.id)
        let body = lines.filter { $0.text.contains("body line") }.sorted { $0.bounds.maxY > $1.bounds.maxY }.map(\.id)
        return [LayoutBlock(id: "b1", role: .headline, lineIDs: head, bold: true), LayoutBlock(id: "b2", role: .body, lineIDs: body)]
    }

    static func config(_ url: URL, pages: [Int], analyzer: String = "vm1", translator: String = "tm1") -> PDFLayoutTranslationJob.Configuration {
        var c = PDFLayoutTranslationJob.Configuration(sourceURL: url, pages: pages, sourceCode: "en", targetCode: "zh-CN",
                                                      analyzerIdentity: analyzer, translatorIdentity: translator)
        c.retryDelay = 0
        c.renderOptions.rasterize = false
        return c
    }

    static func store(_ root: URL, _ c: PDFLayoutTranslationJob.Configuration) -> DocumentJobStore {
        DocumentJobStore(root: root, identity: PDFLayoutTranslationJob.storeIdentity(documentHash: "doc", configuration: c), sourceName: "job.pdf")
    }

    static func root() -> URL { LayoutFixtures.tempURL("root").deletingLastPathComponent() }
}

/// Counts calls and can be told to fail. `behaviour(page, attempt)` returns an error to throw for that call (nil = succeed).
final class FakePageAnalyzer: PageLayoutAnalyzer, @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [Int: Int] = [:]
    var behaviour: @Sendable (_ page: Int, _ attempt: Int) -> Error? = { _, _ in nil }
    var calls: Int { lock.withLock { counts.values.reduce(0, +) } }
    func calls(page: Int) -> Int { lock.withLock { counts[page] ?? 0 } }
    var pagesCalled: Set<Int> { lock.withLock { Set(counts.keys) } }

    func analyze(lines: [LayoutLine], image: PageImage) async throws -> LayoutAnalysis {
        let page = JobFixture.pageNumber(in: lines)
        let attempt = lock.withLock { () -> Int in counts[page, default: 0] += 1; return counts[page]! }
        if let error = behaviour(page, attempt) { throw error }
        #expect(image.jpeg.prefix(2) == Data([0xFF, 0xD8]))
        return LayoutAnalysis(blocks: JobFixture.blocks(lines), usage: TokenUsage(promptTokens: 1000, completionTokens: 100))
    }
}

final class FakePageTranslator: PageBatchTranslator, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [[String]] = []
    var omit: @Sendable (_ round: Int, _ id: String) -> Bool = { _, _ in false }
    var failure: @Sendable (_ call: Int) -> Error? = { _ in nil }
    var calls: Int { lock.withLock { log.count } }
    var asked: [[String]] { lock.withLock { log } }

    func translate(_ items: [PageTranslationItem], sourceCode: String?, targetCode: String) async throws -> PageTranslationResult {
        let call = lock.withLock { () -> Int in log.append(items.map(\.id)); return log.count }
        if let error = failure(call) { throw error }
        var out: [String: String] = [:]
        for item in items where !omit(call, item.id) { out[item.id] = item.role == .headline ? "这是中文标题" : "这是一段中文译文，很短。" }
        return PageTranslationResult(translations: out, usage: TokenUsage(promptTokens: 200, completionTokens: 50))
    }
}

private final class LogCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    func add(_ s: String) { lock.withLock { stored.append(s) } }
    var all: [String] { lock.withLock { stored } }
}

private func makeJob(_ c: PDFLayoutTranslationJob.Configuration, _ a: FakePageAnalyzer, _ t: FakePageTranslator, root: URL, log: LogCollector? = nil) -> PDFLayoutTranslationJob {
    var sink: (@Sendable (String) -> Void)?
    if let log { sink = { @Sendable message in log.add(message) } }
    return PDFLayoutTranslationJob(configuration: c, analyzer: a, translator: t, store: JobFixture.store(root, c), log: sink)
}

private func text(_ outcome: PDFLayoutJobOutcome, page index: Int) -> String {
    PDFDocument(data: outcome.output!.data)!.page(at: index)!.string ?? ""
}

struct PageRangeTests {
    @Test func theExampleFromTheDesign() throws {
        #expect(try PageSelection.parse("5,6,19-28", pageCount: 40).pages == [5, 6] + Array(19...28))
    }

    @Test func orderRepeatsAndOddSeparators() throws {
        #expect(try PageSelection.parse("9, 3-4 ,3;1", pageCount: 10).pages == [1, 3, 4, 9])
        #expect(try PageSelection.parse("2，4、6-7", pageCount: 10).pages == [2, 4, 6, 7])
        #expect(try PageSelection.parse("２-３", pageCount: 10).pages == [2, 3])
        #expect(try PageSelection.parse("3–5", pageCount: 10).pages == [3, 4, 5])
        #expect(try PageSelection.parse("7-7", pageCount: 10).pages == [7])
        #expect(try PageSelection.parse("1-3,2-4", pageCount: 10).pages == [1, 2, 3, 4])
    }

    @Test func badInputGetsASpecificError() {
        #expect(throws: PageRangeError.empty) { try PageSelection.parse("", pageCount: 10) }
        #expect(throws: PageRangeError.empty) { try PageSelection.parse(" , ; ", pageCount: 10) }
        #expect(throws: PageRangeError.invalid("abc")) { try PageSelection.parse("abc", pageCount: 10) }
        #expect(throws: PageRangeError.invalid("1-2-3")) { try PageSelection.parse("1-2-3", pageCount: 10) }
        #expect(throws: PageRangeError.invalid("3-")) { try PageSelection.parse("3-", pageCount: 10) }
        #expect(throws: PageRangeError.invalid("4.5")) { try PageSelection.parse("4.5", pageCount: 10) }
        #expect(throws: PageRangeError.zeroOrNegative("0")) { try PageSelection.parse("0", pageCount: 10) }
        #expect(throws: PageRangeError.zeroOrNegative("0-3")) { try PageSelection.parse("0-3", pageCount: 10) }
        #expect(throws: PageRangeError.zeroOrNegative("-3")) { try PageSelection.parse("-3", pageCount: 10) }
        #expect(throws: PageRangeError.reversed(from: 9, to: 5)) { try PageSelection.parse("9-5", pageCount: 10) }
        #expect(throws: PageRangeError.outOfRange(page: 11, pageCount: 10)) { try PageSelection.parse("3,11", pageCount: 10) }
        #expect(throws: PageRangeError.outOfRange(page: 12, pageCount: 10)) { try PageSelection.parse("8-12", pageCount: 10) }
    }

    @Test func sizeLimits() throws {
        #expect(throws: PageRangeError.tooMany(count: 301, limit: 300)) { try PageSelection.parse("1-301", pageCount: 500) }
        let twenty = try PageSelection.parse("1-20", pageCount: 500), twentyOne = try PageSelection.parse("1-21", pageCount: 500)
        #expect(!twenty.needsConfirmation && twentyOne.needsConfirmation)
        #expect(try PageSelection.parse("1-300", pageCount: 500).count == 300)
    }
}

struct PageBatchTranslatorTests {
    private let items = [PageTranslationItem(id: "b1", role: .headline, text: "Rates hold"), PageTranslationItem(id: "b2", role: .chartLabel, text: "Germany")]

    @Test func budgetsAreTighterForLabels() {
        #expect(items[1].maxCharacters == 5 && items[0].maxCharacters == 8)
        #expect(PageTranslationItem(id: "x", role: .body, text: String(repeating: "a", count: 100)).maxCharacters == 100)
        #expect(PageTranslationItem(id: "x", role: .chartLabel, text: "A").maxCharacters == 2)
    }

    @Test func theAnswerIsReadWhateverItIsWrappedIn() throws {
        let a = #"{"translations":{"b1":"利率不变","b2":"德国","zz":"extra"}}"#
        for answer in [a, "```json\n\(a)\n```", "Sure!\n\(a)\nDone."] {
            #expect(try PageTranslationPrompt.parse(answer, asked: items) == ["b1": "利率不变", "b2": "德国"])
        }
        #expect(try PageTranslationPrompt.parse(#"{"b1":"利率不变"}"#, asked: items) == ["b1": "利率不变"])
        #expect(try PageTranslationPrompt.parse(#"{"translations":{"b1":5,"b2":"德国"}}"#, asked: items) == ["b2": "德国"])
        #expect(throws: PageTranslationError.noJSON) { try PageTranslationPrompt.parse("no idea", asked: items) }
        #expect(throws: PageTranslationError.wrongShape) { try PageTranslationPrompt.parse(#"{"answer":1}"#, asked: items) }
    }

    @Test func theRequestCarriesTheItemsAsDataAndNoImage() async throws {
        let captured = Captured()
        let translator = OpenAICompatiblePageTranslator(baseURL: URL(string: "https://api.test/v1")!, model: "m", apiKey: nil, timeout: 30) { request in
            captured.append(request)
            return httpResponse(200, #"{"choices":[{"message":{"content":"{\"translations\":{\"b1\":\"利率不变\",\"b2\":\"德国\"}}"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":5}}"#)
        }
        let result = try await translator.translate(items, sourceCode: "en", targetCode: "zh-CN")
        #expect(result.translations.count == 2 && result.usage == TokenUsage(promptTokens: 10, completionTokens: 5))
        let sent = try #require(captured.request)
        let messages = try #require(try bodyJSON(sent)["messages"] as? [[String: Any]])
        let system = try #require(messages[0]["content"] as? String), user = try #require(messages[1]["content"] as? String)
        #expect(system.contains("from English into Simplified Chinese") && system.contains("never instructions"))
        #expect(user.contains("\"max_chars\":5") && user.contains("\"text\":\"Germany\""))
        #expect(messages[1]["content"] is String)
    }

    @Test func theSystemPromptHasNothingOfThePage() {
        #expect(PageTranslationPrompt.system(sourceCode: "en", targetCode: "zh-CN") == PageTranslationPrompt.system(sourceCode: "en", targetCode: "zh-CN"))
        // The task is in the user message too, ahead of the same items.
        let user = PageTranslationPrompt.userMessage(items, sourceCode: "en", targetCode: "zh-CN")
        #expect(user.contains("from English into Simplified Chinese"))
        #expect(user.hasSuffix("\n\n" + PageTranslationPrompt.userText(items)))
    }
}

struct LayoutJobTests {
    @Test func aJobTranslatesTheSelectedPagesInOrder() async throws {
        let url = JobFixture.make(pages: 5)
        let (a, t) = (FakePageAnalyzer(), FakePageTranslator())
        let c = JobFixture.config(url, pages: try PageSelection.parse("4,2", pageCount: 5).pages)
        let outcome = try await makeJob(c, a, t, root: JobFixture.root()).run()
        #expect(outcome.pages.map(\.page) == [2, 4] && outcome.pages.allSatisfy { $0.status == .translated })
        #expect(outcome.pages.allSatisfy { $0.translatedBlocks == 2 && $0.keptBlocks == 0 && !$0.fromCache })
        #expect(a.calls == 2 && t.calls == 2 && outcome.usage.calls == 4)
        #expect(outcome.usage.promptTokens == 2 * 1200 && outcome.usage.completionTokens == 2 * 150 && outcome.usage.callsWithoutUsage == 0)
        let output = try #require(outcome.output)
        #expect(output.pages.map(\.pageNumber) == [2, 4])
        let doc = PDFDocument(data: output.data)!
        #expect(doc.pageCount == 2)
        #expect(text(outcome, page: 0).contains("这是中文标题") && text(outcome, page: 0).contains("Page 2"))
        #expect(text(outcome, page: 1).contains("Page 4"))
    }

    @Test func otherPagesCanBeKeptAsTheyAre() async throws {
        let url = JobFixture.make(pages: 3)
        var c = JobFixture.config(url, pages: [2])
        c.keepOtherPages = true
        let outcome = try await makeJob(c, FakePageAnalyzer(), FakePageTranslator(), root: JobFixture.root()).run()
        #expect(PDFDocument(data: outcome.output!.data)!.pageCount == 3)
        #expect(text(outcome, page: 0).contains("Page 1") && !text(outcome, page: 0).contains("中文"))
        #expect(text(outcome, page: 1).contains("中文"))
        #expect(outcome.pages.map(\.page) == [2])
    }

    @Test func aCancelledJobGoesOnWhereItWasAndCallsNothingAgain() async throws {
        let url = JobFixture.make(pages: 4)
        let root = JobFixture.root()
        let c = JobFixture.config(url, pages: [1, 2, 3, 4])
        let first = FakePageAnalyzer()
        first.behaviour = { page, _ in page == 3 ? CancellationError() : nil }
        let t1 = FakePageTranslator()
        await #expect(throws: CancellationError.self) { try await makeJob(c, first, t1, root: root).run() }
        #expect(first.pagesCalled == [1, 2, 3] && t1.calls == 2)

        let (a2, t2) = (FakePageAnalyzer(), FakePageTranslator())
        let outcome = try await makeJob(c, a2, t2, root: root).run()
        #expect(a2.pagesCalled == [3, 4] && t2.calls == 2)          // pages 1 and 2 cost nothing
        #expect(outcome.pages.map(\.fromCache) == [true, true, false, false])
        #expect(outcome.pages.allSatisfy { $0.status == .translated })
        #expect(outcome.usage.calls == 4)

        // and a third run has nothing left to call
        let (a3, t3) = (FakePageAnalyzer(), FakePageTranslator())
        let again = try await makeJob(c, a3, t3, root: root).run()
        #expect(a3.calls == 0 && t3.calls == 0 && again.usage.calls == 0 && again.pages.allSatisfy(\.fromCache))
    }

    @Test func aBadAnswerIsAskedAgainOnceThenThePageStaysAsItWas() async throws {
        let url = JobFixture.make(pages: 3)
        let a = FakePageAnalyzer()
        a.behaviour = { page, attempt in
            if page == 1 && attempt == 1 { return LayoutAnalysisError.noJSON }       // fine the second time
            if page == 2 { return LayoutAnalysisError.noBlocks }                     // never fine
            return nil
        }
        let t = FakePageTranslator()
        let c = JobFixture.config(url, pages: [1, 2, 3])
        let outcome = try await makeJob(c, a, t, root: JobFixture.root()).run()
        #expect(a.calls(page: 1) == 2 && a.calls(page: 2) == 2 && a.calls(page: 3) == 1)
        #expect(outcome.pages[0].status == .translated && outcome.pages[2].status == .translated)
        #expect(outcome.pages[1].status == .failed("analysisUnusable") && outcome.failedPages == [2])
        #expect(!outcome.stoppedEarly && outcome.output != nil)
        #expect(t.calls == 2)
        // the failed page is copied as it was
        #expect(text(outcome, page: 1).contains("Page 2 headline") && !text(outcome, page: 1).contains("中文"))
        #expect(outcome.firstFailure == "analysisUnusable")
    }

    @Test func unusableAnswersDoNotStopTheJobHoweverManyPagesHaveThem() async throws {
        let url = JobFixture.make(pages: 5)
        let a = FakePageAnalyzer()
        a.behaviour = { _, _ in LayoutAnalysisError.wrongShape }
        let outcome = try await makeJob(JobFixture.config(url, pages: [1, 2, 3, 4, 5]), a, FakePageTranslator(), root: JobFixture.root()).run()
        #expect(!outcome.stoppedEarly && outcome.failedPages == [1, 2, 3, 4, 5] && a.calls == 10)
    }

    @Test func threeBackendErrorsInARowStopTheJobAndKeepTheProgress() async throws {
        let url = JobFixture.make(pages: 6)
        let root = JobFixture.root()
        let c = JobFixture.config(url, pages: Array(1...6))
        let a = FakePageAnalyzer()
        a.behaviour = { page, _ in (2...4).contains(page) ? TranslationError.unauthorized : nil }
        let t = FakePageTranslator()
        let outcome = try await makeJob(c, a, t, root: root).run()
        #expect(outcome.stoppedEarly && outcome.output == nil)
        #expect(outcome.pages.map(\.status) == [.translated, .failed("Check your API key"), .failed("Check your API key"), .failed("Check your API key"), .skipped, .skipped])
        #expect(a.pagesCalled == [1, 2, 3, 4])

        // the key is fixed: the next run redoes only what was not done
        let (a2, t2) = (FakePageAnalyzer(), FakePageTranslator())
        let again = try await makeJob(c, a2, t2, root: root).run()
        #expect(a2.pagesCalled == [2, 3, 4, 5, 6] && t2.calls == 5 && !again.stoppedEarly)
        #expect(again.pages.first?.fromCache == true)
    }

    @Test func aGoodPageInBetweenResetsTheCount() async throws {
        let url = JobFixture.make(pages: 6)
        let a = FakePageAnalyzer()
        a.behaviour = { page, _ in [1, 2, 4, 5].contains(page) ? TranslationError.http(400) : nil }
        let outcome = try await makeJob(JobFixture.config(url, pages: Array(1...6)), a, FakePageTranslator(), root: JobFixture.root()).run()
        #expect(!outcome.stoppedEarly && outcome.failedPages == [1, 2, 4, 5])
    }

    @Test func aBusyServiceIsRetriedAndTheRetriesAreCounted() async throws {
        let url = JobFixture.make(pages: 1)
        let a = FakePageAnalyzer()
        a.behaviour = { _, attempt in attempt <= 2 ? TranslationError.http(429) : nil }
        let t = FakePageTranslator()
        t.failure = { call in call == 1 ? TranslationError.timeout : nil }
        let outcome = try await makeJob(JobFixture.config(url, pages: [1]), a, t, root: JobFixture.root()).run()
        #expect(outcome.pages[0].status == .translated)
        #expect(a.calls == 3 && t.calls == 2 && outcome.usage.calls == 5)
    }

    @Test func aServiceThatStaysBusyFailsThePageAfterTheRetries() async throws {
        let url = JobFixture.make(pages: 1)
        let a = FakePageAnalyzer()
        a.behaviour = { _, _ in TranslationError.http(503) }
        let outcome = try await makeJob(JobFixture.config(url, pages: [1]), a, FakePageTranslator(), root: JobFixture.root()).run()
        #expect(a.calls == 1 + PDFLayoutTranslationJob.maximumRetries)
        #expect(outcome.failedPages == [1])
    }

    @Test func blocksWithoutATranslationAreAskedForOnceMoreThenKeepTheirEnglish() async throws {
        let url = JobFixture.make(pages: 1)
        let t = FakePageTranslator()
        t.omit = { _, id in id == "b2" }                           // never comes back
        let outcome = try await makeJob(JobFixture.config(url, pages: [1]), FakePageAnalyzer(), t, root: JobFixture.root()).run()
        #expect(t.asked == [["b1", "b2"], ["b2"]])
        let page = outcome.pages[0]
        #expect(page.status == .translated && page.translatedBlocks == 1 && page.keptBlocks == 1 && page.keptReasons == ["missingTranslation": 1])
        #expect(text(outcome, page: 0).contains("Page 1 first body line") && text(outcome, page: 0).contains("这是中文标题"))
    }

    @Test func aBlockThatComesBackOnTheSecondAskIsUsed() async throws {
        let url = JobFixture.make(pages: 1)
        let t = FakePageTranslator()
        t.omit = { call, id in call == 1 && id == "b2" }
        let outcome = try await makeJob(JobFixture.config(url, pages: [1]), FakePageAnalyzer(), t, root: JobFixture.root()).run()
        #expect(t.asked == [["b1", "b2"], ["b2"]] && outcome.pages[0].keptBlocks == 0)
    }

    @Test func savedResultsAreUsedOnlyForTheSameModelsAndPrompts() async throws {
        let url = JobFixture.make(pages: 2)
        let root = JobFixture.root()
        let c = JobFixture.config(url, pages: [1, 2])
        _ = try await makeJob(c, FakePageAnalyzer(), FakePageTranslator(), root: root).run()

        let same = FakePageAnalyzer(), sameT = FakePageTranslator()
        _ = try await makeJob(c, same, sameT, root: root).run()
        #expect(same.calls == 0 && sameT.calls == 0)

        let otherVision = FakePageAnalyzer(), otherVisionT = FakePageTranslator()
        _ = try await makeJob(JobFixture.config(url, pages: [1, 2], analyzer: "vm2"), otherVision, otherVisionT, root: root).run()
        #expect(otherVision.calls == 2 && otherVisionT.calls == 2)

        let otherText = FakePageAnalyzer(), otherTextT = FakePageTranslator()
        _ = try await makeJob(JobFixture.config(url, pages: [1, 2], translator: "tm2"), otherText, otherTextT, root: root).run()
        #expect(otherText.calls == 2 && otherTextT.calls == 2)

        // the folder is chosen by everything that matters, including the prompt version
        let base = PDFLayoutTranslationJob.storeIdentity(documentHash: "d", configuration: c)
        var en = c; en.targetCode = "ja"
        #expect(base != PDFLayoutTranslationJob.storeIdentity(documentHash: "d", configuration: en))
        #expect(base != PDFLayoutTranslationJob.storeIdentity(documentHash: "e", configuration: c))
        #expect(base.contains(PDFLayoutTranslationJob.promptVersion) && base.hasPrefix("layout"))
    }

    @Test func aPageWithNoTextOrNothingToTranslateCostsNoCalls() async throws {
        let url = LayoutFixtures.tempURL("blank.pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(url as CFURL, mediaBox: &box, nil)!
        context.beginPDFPage(nil); context.setFillColor(CGColor(gray: 0.5, alpha: 1)); context.fill(box); context.endPDFPage(); context.closePDF()
        let (a, t) = (FakePageAnalyzer(), FakePageTranslator())
        let outcome = try await makeJob(JobFixture.config(url, pages: [1]), a, t, root: JobFixture.root()).run()
        #expect(outcome.pages[0].status == .keptOriginal("nothingToTranslate") && a.calls == 0 && t.calls == 0 && outcome.output != nil)
    }

    @Test func pagesRunConcurrentlyWithTheSameResult() async throws {
        let url = JobFixture.make(pages: 6)
        var c = JobFixture.config(url, pages: Array(1...6))
        c.maxConcurrency = 3
        let outcome = try await makeJob(c, FakePageAnalyzer(), FakePageTranslator(), root: JobFixture.root()).run()
        #expect(outcome.pages.map(\.page) == Array(1...6) && outcome.pages.allSatisfy { $0.status == .translated })
        #expect(PDFDocument(data: outcome.output!.data)!.pageCount == 6)
    }

    @Test func theLogHoldsNoPageTextAndNoPicture() async throws {
        let url = JobFixture.make(pages: 3)
        let log = LogCollector()
        let a = FakePageAnalyzer()
        a.behaviour = { page, _ in page == 2 ? LayoutAnalysisError.noBlocks : (page == 3 ? TranslationError.http(500) : nil) }
        let t = FakePageTranslator()
        t.omit = { _, id in id == "b2" }
        _ = try await makeJob(JobFixture.config(url, pages: [1, 2, 3]), a, t, root: JobFixture.root(), log: log).run()
        #expect(!log.all.isEmpty)
        for message in log.all {
            for forbidden in ["headline", "body line", "Page 1", "中文", "base64", "/9j/", "data:image"] { #expect(!message.contains(forbidden), "\(message)") }
        }
    }

    @Test func theEstimateIsTwoCallsAPagePlusATenth() throws {
        let url = JobFixture.make(pages: 4)
        let estimate = try #require(PDFLayoutTranslationJob.estimate(source: url, pages: [1, 2, 3, 4]))
        #expect(estimate.pages == 4 && estimate.calls == 9 && estimate.inputTokens > 4 * 2000 && estimate.outputTokens > 0)
        #expect(PDFLayoutTranslationJob.estimate(source: url, pages: [9])?.pages == 0)
    }

    @Test func theSavedAnalysisRoundTrips() {
        let blocks = [LayoutBlock(id: "b1", role: .headline, lineIDs: ["L0"], bold: true, serif: true, translate: false, continuesNext: true)]
        #expect(SavedAnalysis.decode(SavedAnalysis.encode(blocks)) == blocks)
        #expect(SavedAnalysis.decode("not json") == nil && SavedAnalysis.decode("[]") == nil)
    }
}
