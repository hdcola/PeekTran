import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import PeekTranCore

// Pages that only look translated, very large pages and retries. Made-up text only.

private func entry(_ id: String, _ text: String) -> PageTranslationItem { PageTranslationItem(id: id, role: .body, text: text) }

/// Answers whatever it is asked with fixed text; `refuse` makes a batch unusable.
private final class ScriptedTranslator: PageBatchTranslator, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [[String]] = []
    var asked: [[String]] { lock.withLock { log } }
    var refuse: @Sendable (_ ids: [String]) -> Error? = { _ in nil }

    func translate(_ items: [PageTranslationItem], sourceCode: String?, targetCode: String) async throws -> PageTranslationResult {
        let ids = items.map(\.id)
        lock.withLock { log.append(ids) }
        if let error = refuse(ids) { throw error }
        return PageTranslationResult(translations: Dictionary(uniqueKeysWithValues: ids.map { ($0, "这是一段中文译文。") }))
    }
}

/// One block per line; refuses more than `limit` lines as a cut-off answer.
private final class PerLineAnalyzer: PageLayoutAnalyzer, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [[String]] = []
    var asked: [[String]] { lock.withLock { log } }
    var limit = Int.max

    func analyze(lines: [LayoutLine], image: PageImage) async throws -> LayoutAnalysis {
        lock.withLock { log.append(lines.map(\.text)) }
        if lines.count > limit { throw TranslationError.truncated }
        return LayoutAnalysis(blocks: lines.enumerated().map { LayoutBlock(id: "b\($0.offset + 1)", lineIDs: [$0.element.id]) })
    }
}

private func drawText(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat, in context: CGContext) {
    let attributed = NSAttributedString(string: text, attributes: [
        .font: CTFontCreateWithName("Helvetica" as CFString, size, nil),
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.1, alpha: 1),
    ])
    context.textPosition = CGPoint(x: x, y: y)
    CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
}

private func onePage(_ draw: (CGContext) -> Void) -> URL {
    let url = LayoutFixtures.tempURL("page.pdf")
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let context = CGContext(url as CFURL, mediaBox: &box, nil)!
    context.beginPDFPage(nil)
    context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(box)
    draw(context)
    context.endPDFPage()
    context.closePDF()
    return url
}

/// `words` lines with words in the left column and `numbers` lines of digits in the right one.
private func tablePage(words: Int, numbers: Int) -> URL {
    onePage { context in
        for i in 0..<words { drawText("Row label \(i)", x: 40, y: 780 - CGFloat(i) * 4, size: 3, in: context) }
        for i in 0..<numbers { drawText("\(1000 + i)", x: 400, y: 780 - CGFloat(i) * 4, size: 3, in: context) }
    }
}

private func run(_ url: URL, _ analyzer: PageLayoutAnalyzer, _ translator: PageBatchTranslator) async throws -> PDFLayoutJobOutcome {
    let c = JobFixture.config(url, pages: [1])
    return try await PDFLayoutTranslationJob(configuration: c, analyzer: analyzer, translator: translator, store: nil).run()
}

struct LayoutAnswerTests {
    private let asked = [entry("b1", "One"), entry("b2", "Two"), entry("b3", "Three")]

    @Test func bareQuotesInsideATranslationDoNotLoseTheAnswer() throws {
        let answer = """
        {"translations":{"b1":"向"未来基金"提供资金","b2":"他说："可以。"","b3":"第一行
        第二行 \\"引号\\""}}
        """
        #expect(try PageTranslationPrompt.parse(answer, asked: asked)
                == ["b1": "向\"未来基金\"提供资金", "b2": "他说：\"可以。\"", "b3": "第一行\n第二行 \"引号\""])
    }

    @Test func aFencedBrokenAnswerIsStillReadAndUnknownIdsAreDropped() throws {
        let answer = "```json\n{\"b1\": \"所谓\"安全\"\",\n \"zz\": \"多余\",\n \"b2\": \"二\"}\n```\nDone."
        #expect(try PageTranslationPrompt.parse(answer, asked: asked) == ["b1": "所谓\"安全\"", "b2": "二"])
    }

    @Test func proseIsStillNoAnswer() {
        #expect(throws: PageTranslationError.noJSON) { try PageTranslationPrompt.parse("b1 is One", asked: asked) }
    }
}

struct LayoutBatchTests {
    @Test func aBatchThatGivesNothingIsAskedInHalves() async throws {
        let url = JobFixture.make(pages: 1)
        let translator = ScriptedTranslator()
        translator.refuse = { $0.count > 1 ? PageTranslationError.noJSON : nil }
        let outcome = try await run(url, FakePageAnalyzer(), translator)
        #expect(translator.asked == [["b1", "b2"], ["b1"], ["b2"]])
        #expect(outcome.pages[0].status == .translated && outcome.pages[0].translatedBlocks == 2 && !outcome.pages[0].isPartial)
    }

    @Test func aPageWithNoUsableTranslationIsFailedNotTranslated() async throws {
        let translator = ScriptedTranslator()
        translator.refuse = { _ in PageTranslationError.noJSON }
        let outcome = try await run(JobFixture.make(pages: 1), FakePageAnalyzer(), translator)
        #expect(outcome.pages[0].status == .failed("translationUnusable") && outcome.failedPages == [1])
        #expect(PDFDocument(data: try #require(outcome.output).data)?.page(at: 0)?.string?.contains("first body line") == true)
    }

    @Test func aCutOffTranslationSaysSoWithoutBlamingTheModelKind() async throws {
        let translator = ScriptedTranslator()
        translator.refuse = { _ in TranslationError.truncated }
        let outcome = try await run(JobFixture.make(pages: 1), FakePageAnalyzer(), translator)
        #expect(outcome.pages[0].status == .failed(PDFLayoutTranslationJob.truncatedMessage))
        #expect(PDFLayoutTranslationJob.truncatedMessage != TranslationError.truncated.message)
    }
}

struct LayoutEchoTests {
    @Test func ofTwoOverlappingBlocksTheSmallerOneIsGivenUp() throws {
        let url = onePage { context in
            for i in 0..<4 { drawText("A long paragraph of the left column, line \(i)", x: 60, y: 700 - CGFloat(i) * 14, size: 11, in: context) }
            drawText("Stray", x: 400, y: 686, size: 11, in: context)
            drawText("Box entry", x: 60, y: 560, size: 11, in: context)
        }
        let page = try #require(PDFDocument(url: url)?.page(at: 0))
        let lines = PDFLayoutExtractor.lines(of: page)
        let ids = { (word: String) in lines.filter { $0.text.contains(word) }.map(\.id) }
        let blocks = [LayoutBlock(id: "b1", lineIDs: ids("paragraph")), LayoutBlock(id: "b2", role: .sidebar, lineIDs: ids("Stray") + ids("Box"))]
        let input = LayoutPageInput(pageNumber: 1, box: page.bounds(for: .cropBox), lines: lines, blocks: blocks,
                                    translations: ["b1": String(repeating: "左栏的长段落。", count: 8), "b2": "边栏条目，这里有一些文字"])
        let items = try PDFLayoutRenderer.render(source: url, pages: [input]).pages[0].items
        #expect(items.first { $0.id == "b1" }?.status == .drawn)
        #expect(items.first { $0.id == "b2" }?.status == .kept(.failedSelfCheck))
    }
}

struct LayoutLargePageTests {
    @Test func numberLinesAreNotSentAndTheRestGoesInParts() async throws {
        let analyzer = PerLineAnalyzer()
        let outcome = try await run(tablePage(words: 180, numbers: 150), analyzer, ScriptedTranslator())
        #expect(analyzer.asked.map(\.count) == [180])
        #expect(analyzer.asked.joined().allSatisfy { $0.hasPrefix("Row label") })
        #expect(outcome.failedPages.isEmpty)

        let parts = PerLineAnalyzer()
        _ = try await run(tablePage(words: 190, numbers: 100), parts, ScriptedTranslator())
        #expect(parts.asked.map(\.count) == [190])
    }

    @Test func aPageOfManyWordLinesIsAnalysedInParts() async throws {
        let url = onePage { context in
            for column in 0..<2 {
                for i in 0..<150 { drawText("Item \(column) \(i)", x: 40 + CGFloat(column) * 300, y: 780 - CGFloat(i) * 5, size: 3, in: context) }
            }
        }
        let analyzer = PerLineAnalyzer()
        let outcome = try await run(url, analyzer, ScriptedTranslator())
        #expect(analyzer.asked.map(\.count) == [150, 150])
        #expect(outcome.pages[0].translatedBlocks + outcome.pages[0].keptBlocks == 300)
    }

    @Test func aCutOffAnalysisIsAskedInHalves() async throws {
        let analyzer = PerLineAnalyzer()
        analyzer.limit = 50
        let outcome = try await run(tablePage(words: 80, numbers: 0), analyzer, ScriptedTranslator())
        #expect(analyzer.asked.map(\.count) == [80, 40, 40])
        #expect(outcome.failedPages.isEmpty)
    }
}

struct LayoutPartialPageTests {
    private let long = String(repeating: "Some sentence that stays in the original language. ", count: 6)

    private func report(_ items: [LayoutItem], lines: [LayoutLine] = []) -> PageReport {
        var report = PageReport(page: 1, status: .translated)
        report.measureCoverage(input: LayoutPageInput(pageNumber: 1, box: .zero, lines: lines, blocks: [], translations: [:]), items: items)
        return report
    }

    private func item(_ status: LayoutItem.Status, _ source: String) -> LayoutItem {
        LayoutItem(id: "b", blockIDs: ["b"], role: .body, status: status, source: source, translation: nil, covers: [], coverColors: [],
                   frames: [], style: nil, usedHeights: [], lineBounds: [], originalSize: 10, minimumSize: 7)
    }

    @Test func aParagraphLeftBehindMakesThePagePartialWithItsReason() {
        let page = report([item(.drawn, "Short title"), item(.kept(.failedSelfCheck), long)])
        #expect(page.isPartial && page.partialReason == "failedSelfCheck" && page.untranslatedCharacters == long.count)
    }

    @Test func linesTheAnalysisLeftOutCount() {
        let line = LayoutLine(id: "L0", text: long, bounds: .zero, size: 10)
        let page = report([item(.drawn, long)], lines: [line])
        #expect(page.isPartial && page.partialReason == "unassigned")
    }

    @Test func whatIsMeantToStayDoesNotCount() {
        let page = report([item(.drawn, long), item(.kept(.notTranslatable), long), item(.kept(.belowMinimumSize), "GDP")])
        #expect(!page.isPartial && page.partialReason == nil)
    }

    @Test func linesLeftInTheOriginalStaySelectableOnARasterisedPage() throws {
        let url = onePage { context in
            drawText("Alpha heading to translate", x: 60, y: 700, size: 14, in: context)
            drawText("Bravo paragraph that stays English", x: 60, y: 600, size: 12, in: context)
        }
        let document = try #require(PDFDocument(url: url))
        let page = try #require(document.page(at: 0))
        let lines = PDFLayoutExtractor.lines(of: page)
        let blocks = lines.enumerated().map { LayoutBlock(id: "b\($0.offset + 1)", lineIDs: [$0.element.id]) }
        let input = LayoutPageInput(pageNumber: 1, box: page.bounds(for: .cropBox), lines: lines, blocks: blocks, translations: ["b1": "标题"])
        let result = try PDFLayoutRenderer.render(source: url, pages: [input])
        let text = try #require(PDFDocument(data: result.data)?.page(at: 0)?.string)
        #expect(text.contains("Bravo paragraph that stays English") && text.contains("标题"))
        #expect(!text.contains("Alpha heading"))
    }

    @Test func aMarkFarFromItsLineDoesNotStretchTheLine() throws {
        let url = onePage { context in
            drawText("28 A short entry", x: 60, y: 100, size: 9, in: context)
            drawText("⏩", x: 520, y: 100, size: 9, in: context)
        }
        let lines = PDFLayoutExtractor.lines(of: try #require(PDFDocument(url: url)?.page(at: 0)))
        let entry = try #require(lines.first { $0.text.contains("short entry") })
        #expect(entry.bounds.maxX < 200 && entry.trailingMark == nil)
    }
}

@MainActor
struct LayoutRetryTests {
    @Test func aRetryAsksOnlyForTheFailedPage() async throws {
        let url = JobFixture.make(pages: 3)
        let root = JobFixture.root()
        let c = JobFixture.config(url, pages: [1, 2, 3])
        let store = { DocumentJobStore(root: root, identity: PDFLayoutTranslationJob.storeIdentity(documentHash: "d", configuration: c), sourceName: "job.pdf") }
        // Page 1 comes out with one block missing, page 2 fails.
        let first = ScriptedTranslator()
        let analyzer = FakePageAnalyzer()
        analyzer.behaviour = { page, attempt in page == 2 && attempt == 1 ? TranslationError.http(400) : nil }
        let partial = FakePageTranslator()
        partial.omit = { call, id in call <= 2 && id == "b2" }
        _ = try await PDFLayoutTranslationJob(configuration: c, analyzer: analyzer, translator: partial, store: store()).run()

        var again = c
        again.settledPages = [1, 3]
        let outcome = try await PDFLayoutTranslationJob(configuration: again, analyzer: analyzer, translator: first, store: store()).run()
        #expect(first.asked.count == 1 && outcome.usage.calls == 2, "only the page that failed is asked for")
        #expect(outcome.failedPages.isEmpty && outcome.pages[0].keptBlocks == 1)
    }
}

private let english = "But the buyers would take the new threats more seriously if the sellers made a real effort to widen their trade. That means fewer forms and more places to buy from."

/// Hands `b1` back in English, reworded a little, every time it is asked.
private struct StubbornTranslator: PageBatchTranslator {
    func translate(_ items: [PageTranslationItem], sourceCode: String?, targetCode: String) async throws -> PageTranslationResult {
        PageTranslationResult(translations: Dictionary(uniqueKeysWithValues: items.map {
            ($0.id, $0.id == "b1" ? $0.text.replacingOccurrences(of: "buyers", with: "purchasers") : "这是一段中文译文。")
        }))
    }
}

/// `b1` runs on into `b2`'s translation while both are asked together.
private final class RunOnTranslator: PageBatchTranslator, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [[String]] = []
    var asked: [[String]] { lock.withLock { log } }
    func translate(_ items: [PageTranslationItem], sourceCode: String?, targetCode: String) async throws -> PageTranslationResult {
        lock.withLock { log.append(items.map(\.id)) }
        let box = "本栏目其他文章：七十二 重返银幕；七十三 瞄准目标；七十四 中东之旅"
        return PageTranslationResult(translations: Dictionary(uniqueKeysWithValues: items.map {
            ($0.id, $0.id == "b2" ? box : (items.count > 1 ? "正文译文。\n" + box : "正文译文。"))
        }))
    }
}

struct LayoutUntranslatedTests {
    private func untranslated(_ translation: String, source: String = english, target: String = "zh-Hans") -> Bool {
        PageTranslationCheck.isUntranslated(translation, source: source, sourceCode: "en", targetCode: target)
    }

    @Test func englishHandedBackIsNotATranslation() {
        #expect(untranslated(english))
        #expect(untranslated(english.replacingOccurrences(of: "sellers", with: "vendors")))
        #expect(untranslated(String(repeating: "这是已经译好的一句话。", count: 12) + english), "English from some point on")
    }

    @Test func aTranslationWithNamesOrAListOfNamesIsOne() {
        #expect(!untranslated("但如果卖家认真拓宽贸易渠道，买家会更重视新的威胁（见 Hugging Face 与 OpenAI）。"))
        let list = "Sources: CME Group; FactSet; LME; NOREXECO; NZ Wool Services; Thompson Lloyd & Ewart; USDA"
        #expect(!untranslated("资料来源：CME Group；FactSet；LME；NOREXECO；NZ Wool Services；Thompson Lloyd & Ewart；USDA", source: list))
        #expect(!untranslated("Germany", source: "Germany"))
        #expect(!untranslated("Mais les acheteurs prendraient ces nouvelles menaces plus au sérieux si les vendeurs élargissaient leur commerce.", target: "fr"))
        #expect(untranslated(english, target: "fr"))
    }

    private func twoBlocks() -> (URL, PageLayoutAnalyzer) {
        let url = onePage { context in
            drawText("But the buyers would take the new threats more seriously if the sellers", x: 60, y: 700, size: 10, in: context)
            drawText("made a real effort to widen their trade. That means fewer forms and more places.", x: 60, y: 688, size: 10, in: context)
            drawText("A second block of the page, set on one line that is long enough for all of the box", x: 60, y: 500, size: 10, in: context)
        }
        final class Pairs: PageLayoutAnalyzer {
            func analyze(lines: [LayoutLine], image: PageImage) async throws -> LayoutAnalysis {
                LayoutAnalysis(blocks: [LayoutBlock(id: "b1", lineIDs: lines.dropLast().map(\.id)), LayoutBlock(id: "b2", lineIDs: [lines.last!.id])])
            }
        }
        return (url, Pairs())
    }

    @Test func aParagraphThatStaysEnglishMakesThePagePartial() async throws {
        let (url, analyzer) = twoBlocks()
        let outcome = try await run(url, analyzer, StubbornTranslator())
        let page = outcome.pages[0]
        #expect(page.translatedBlocks == 1 && page.keptReasons == ["missingTranslation": 1])
        #expect(page.isPartial && page.partialReason == "missingTranslation")
        #expect(outcome.usage.calls == 3, "analysis, the page, and the paragraph once more")
    }

    @Test func aTranslationThatRunsOnIntoItsNeighbourIsAskedAgainAlone() async throws {
        let (url, analyzer) = twoBlocks()
        let translator = RunOnTranslator()
        let outcome = try await run(url, analyzer, translator)
        #expect(translator.asked == [["b1", "b2"], ["b1"]])
        let data = try #require(outcome.output).data
        let text = try #require(PDFDocument(data: data)?.page(at: 0)?.string)
        #expect(text.components(separatedBy: "重返银幕").count == 2)
    }
}

struct LayoutTableRowTests {
    @Test func theValueOfATableRowIsItsOwnLine() throws {
        let url = onePage { context in
            drawText("Northland Topix", x: 40, y: 600, size: 6, in: context)
            drawText("4,154.1", x: 120, y: 600, size: 6, in: context)
            drawText("Sales rose to 40 in 2025", x: 40, y: 500, size: 6, in: context)
        }
        let lines = PDFLayoutExtractor.lines(of: try #require(PDFDocument(url: url)?.page(at: 0)))
        #expect(lines.map(\.text) == ["Northland Topix", "4,154.1", "Sales rose to 40 in 2025"])
        #expect(lines.map(\.isColumnValue) == [false, true, false])
        #expect(lines[0].bounds.maxX < 100 && lines[1].bounds.minX > 110)
        #expect(lines.map(\.id) == ["L0", "L1", "L2"])
    }

    @Test func wordsHandedOutTwiceAreDroppedButColumnHeadingsAreNot() {
        func line(_ text: String, x: CGFloat, width: CGFloat) -> LayoutLine {
            LayoutLine(id: "L", text: text, bounds: CGRect(x: x, y: 100, width: width, height: 6), size: 6)
        }
        let row = [line("Northland AEX", x: 30, width: 50), line("AEX", x: 62, width: 18), line("AEX", x: 62, width: 18)]
        #expect(PDFLayoutExtractor.removingRepeats(row, columnParts: [0]).map(\.text) == ["Northland AEX"])
        let headings = [line("rate balance balance", x: 30, width: 300), line("balance", x: 200, width: 40)]
        #expect(PDFLayoutExtractor.removingRepeats(headings, columnParts: []).count == 2)
    }

    @Test func oneUntranslatedParagraphIsEnoughToBePartial() {
        #expect(PageReport.isPartial(missed: 130, longest: 130, total: 5000))
        #expect(!PageReport.isPartial(missed: 130, longest: 60, total: 5000))
    }
}

struct LayoutColumnTests {
    @Test func aBlockThatRunsIntoTheNextColumnIsCutButStaysOneParagraph() {
        func line(_ id: String, _ x: CGFloat, _ y: CGFloat) -> (String, LayoutLine) {
            (id, LayoutLine(id: id, text: "words", bounds: CGRect(x: x, y: y, width: 150, height: 9), size: 9))
        }
        let lines = Dictionary(uniqueKeysWithValues: [line("a", 215, 114), line("b", 375, 344), line("c", 375, 334)])
        let parts = LayoutPlanner.separatingColumns([LayoutBlock(id: "b1", lineIDs: ["a", "b", "c"])], lines: lines)
        #expect(parts.map(\.lineIDs) == [["a"], ["b", "c"]])
        #expect(parts.map(\.continuesNext) == [true, false])
        #expect(LayoutPlanner.chains(of: parts, lines: lines).count == 1)
        let label = LayoutBlock(id: "b2", role: .chartLabel, lineIDs: ["a", "b"])
        #expect(LayoutPlanner.separatingColumns([label], lines: lines) == [label])
    }
}

// Maps, legends, pie charts, fact boxes and tables of contents.

private func line(_ id: String, _ text: String, x: CGFloat, y: CGFloat, width: CGFloat = 80, height: CGFloat = 10) -> LayoutLine {
    LayoutLine(id: id, text: text, bounds: CGRect(x: x, y: y, width: width, height: height), size: height)
}

private func byID(_ lines: [LayoutLine]) -> [String: LayoutLine] { Dictionary(uniqueKeysWithValues: lines.map { ($0.id, $0) }) }

struct LayoutInfographicTests {
    @Test func aBlockListWithoutItsObjectIsRead() throws {
        let lines = [line("L0", "Heading", x: 0, y: 100)]
        let answer = "Here are the blocks [in order]:\n```json\n[{\"role\": \"headline\", \"lines\": [\"L0\"]}]\n```"
        #expect(try LayoutAnalysisParser.parse(answer, lines: lines).blocks.map(\.lineIDs) == [["L0"]])
    }

    @Test func wordsOnAMapOrAChartAreTranslatedWhateverTheAnalysisSaid() {
        let lines = [line("L0", "NORTHLAND", x: 0, y: 100), line("L1", "1,200", x: 0, y: 80), line("L2", "ACME", x: 0, y: 60),
                     line("L3", "www.example.org", x: 0, y: 40)]
        let blocks = [LayoutBlock(id: "a", role: .chartLabel, lineIDs: ["L0"], translate: false),
                      LayoutBlock(id: "b", role: .chartLabel, lineIDs: ["L1"], translate: false),
                      LayoutBlock(id: "c", role: .other, lineIDs: ["L2"], translate: false),
                      LayoutBlock(id: "d", role: .caption, lineIDs: ["L3"], translate: false)]
        #expect(LayoutPlanner.translatingWords(blocks, lines: byID(lines)).map(\.translate) == [true, false, false, false])
    }

    @Test func namesSideBySideAreLabelsOfTheirOwnAndAWrappedNameIsOne() {
        let lines = [line("L0", "Northland", x: 0, y: 100), line("L1", "Southland", x: 200, y: 100),
                     line("L2", "United", x: 100, y: 60), line("L3", "Provinces", x: 100, y: 49),
                     line("L4", "Allied areas", x: 300, y: 40, height: 9), line("L5", "Other areas", x: 300, y: 27, height: 9)]
        let block = LayoutBlock(id: "m", role: .chartLabel, lineIDs: lines.map(\.id))
        let groups = LayoutPlanner.separatingChartLabels([block], lines: byID(lines)).map(\.lineIDs)
        #expect(Set(groups) == [["L0"], ["L1"], ["L2", "L3"], ["L4"], ["L5"]])
    }

    @Test func theItemsOfAFactBoxAreSeparateParagraphs() {
        let lines = [line("L0", "The first fact runs", x: 0, y: 200), line("L1", "over two lines.", x: 0, y: 189),
                     line("L2", "The second one is", x: 0, y: 173), line("L3", "also two lines.", x: 0, y: 162),
                     line("L4", "A third stands apart", x: 0, y: 130)]
        let block = LayoutBlock(id: "s", role: .sidebar, lineIDs: lines.map(\.id))
        #expect(LayoutPlanner.separatingParagraphs([block], lines: byID(lines)).map(\.lineIDs) == [["L0", "L1"], ["L2", "L3"], ["L4"]])
    }

    @Test func eachEntryOfAContentsListIsSetOnItsOwnLine() {
        var lines = [line("L0", "Rifle", x: 60, y: 100), line("L1", "Company", x: 60, y: 89), line("L2", "Engineer", x: 60, y: 75)]
        lines[0].isListEntry = true
        lines[2].isListEntry = true
        let block = LayoutBlock(id: "t", lineIDs: lines.map(\.id))
        #expect(LayoutPlanner.separatingListEntries([block], lines: byID(lines)).map(\.lineIDs) == [["L0", "L1"], ["L2"]])
    }

    @Test func thePageNumbersOfAContentsListStayWhereTheyAre() throws {
        let url = onePage { context in
            for (index, name) in ["Alpha chapter", "Bravo chapter", "Charlie chapter"].enumerated() {
                let y = 700 - CGFloat(index) * 16
                drawText("\(8 + index)", x: 40, y: y, size: 12, in: context)
                drawText(name, x: 90, y: y, size: 12, in: context)
            }
        }
        defer { try? FileManager.default.removeItem(at: url) }
        let page = try #require(PDFDocument(url: url)?.page(at: 0))
        let lines = PDFLayoutExtractor.lines(of: page)
        #expect(lines.filter(\.isColumnValue).map(\.text) == ["8", "9", "10"])
        #expect(lines.filter(\.isListEntry).map(\.text) == ["Alpha chapter", "Bravo chapter", "Charlie chapter"])
    }

    @Test func aPageWhereNothingCouldBeSetSaysSoWithItsReason() async throws {
        let url = onePage { context in
            var seed: UInt64 = 7
            for x in stride(from: 40, to: 400, by: 2) {
                for y in stride(from: 660, to: 740, by: 2) {
                    seed = seed &* 6364136223846793005 &+ 1
                    context.setFillColor(CGColor(gray: CGFloat(seed >> 56) / 255, alpha: 1))
                    context.fill(CGRect(x: x, y: y, width: 2, height: 2))
                }
            }
            drawText("Words lying on a noisy picture", x: 60, y: 700, size: 14, in: context)
        }
        defer { try? FileManager.default.removeItem(at: url) }
        let outcome = try await run(url, PerLineAnalyzer(), ScriptedTranslator())
        let report = try #require(outcome.pages.first)
        #expect(report.status == .keptOriginal("notSet"))
        #expect(report.partialReason == "busyBackground" && report.untranslatedCharacters > 0)
    }
}
