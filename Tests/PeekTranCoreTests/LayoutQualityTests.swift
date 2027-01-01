import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import PeekTranCore

/// Pages made here with Core Graphics; no real document is involved.
private func textLines(_ n: Int, prefix: String = "Line number") -> [LayoutLine] {
    (0..<n).map { LayoutLine(id: "L\($0)", text: "\(prefix) \($0) of the page", bounds: CGRect(x: 50, y: 700 - CGFloat($0) * 14, width: 200, height: 12), size: 10) }
}

struct ChainSkippingTests {
    @Test func aContinuationSkipsChartBlocksBetweenItsHalves() {
        let blocks = [
            LayoutBlock(id: "p1", lineIDs: ["a"]),
            LayoutBlock(id: "p2", lineIDs: ["b"], continuesNext: true),
            LayoutBlock(id: "title", role: .chartTitle, lineIDs: ["c"]),
            LayoutBlock(id: "label", role: .chartLabel, lineIDs: ["d"]),
            LayoutBlock(id: "head", role: .runningHead, lineIDs: ["e"]),
            LayoutBlock(id: "p2b", lineIDs: ["f"]),
            LayoutBlock(id: "p3", lineIDs: ["g"]),
        ]
        let chains = LayoutPlanner.chains(of: blocks).map { $0.map(\.id) }
        #expect(chains.contains(["p2", "p2b"]))
        #expect(chains.contains(["title"]) && chains.contains(["label"]) && chains.contains(["head"]))
        #expect(chains.flatMap { $0 }.sorted() == blocks.map(\.id).sorted())
        #expect(chains.contains(["p1"]) && chains.contains(["p3"]))
    }

    @Test func aContinuationOnANonBodyBlockIsIgnoredAndTheLastParagraphEndsItsChain() {
        let blocks = [
            LayoutBlock(id: "t", role: .chartTitle, lineIDs: ["a"], continuesNext: true),
            LayoutBlock(id: "p", lineIDs: ["b"]),
            LayoutBlock(id: "last", lineIDs: ["c"], continuesNext: true),
        ]
        let chains = LayoutPlanner.chains(of: blocks).map { $0.map(\.id) }
        #expect(chains == [["t"], ["p"], ["last"]])
    }

    @Test func theChartBlocksBetweenTheHalvesAreDrawnAndTheChainIsTranslatedTogether() {
        let lines = [
            LayoutLine(id: "a", text: "A paragraph that starts in column one and", bounds: CGRect(x: 50, y: 700, width: 200, height: 12), size: 10),
            LayoutLine(id: "t", text: "Chart title here", bounds: CGRect(x: 50, y: 600, width: 100, height: 12), size: 10),
            LayoutLine(id: "b", text: "carries on in column two of the page.", bounds: CGRect(x: 320, y: 700, width: 200, height: 12), size: 10),
        ]
        let input = LayoutPageInput(pageNumber: 1, box: CGRect(x: 0, y: 0, width: 612, height: 792), lines: lines, blocks: [
            LayoutBlock(id: "p", lineIDs: ["a"], continuesNext: true),
            LayoutBlock(id: "t", role: .chartTitle, lineIDs: ["t"]),
            LayoutBlock(id: "q", lineIDs: ["b"]),
        ], translations: ["p": "一个段落从第一栏开始，并在第二栏继续。", "t": "图表标题"])
        let plan = LayoutPlanner.plan(input, raster: nil)
        let chain = plan.items.first { $0.blockIDs == ["p", "q"] }
        #expect(chain?.status == .drawn && chain?.frames.count == 2)
        #expect(plan.items.first { $0.id == "t" }?.status == .drawn)
        #expect(LayoutQualityChecker.check(plan: plan, blocks: input.blocks).isEmpty)
    }
}

struct ParserRuleTests {
    func parse(_ text: String, _ l: [LayoutLine] = textLines(6)) throws -> LayoutAnalysis { try LayoutAnalysisParser.parse(text, lines: l) }

    @Test func runningHeadsAndPageNumbersAreNeverTranslatedWhateverTheModelSays() throws {
        let a = try parse(#"{"blocks":[{"role":"running_head","lines":["L0"],"translate":true},{"role":"page_number","lines":["L1"],"translate":true},{"role":"body","lines":["L2"],"translate":true}]}"#)
        #expect(a.blocks.map(\.translate) == [false, false, true])
    }

    @Test func aPrinterCodeIsNotTranslatedButAShortWordIs() throws {
        let l = [LayoutLine(id: "L0", text: "C002", bounds: CGRect(x: 10, y: 10, width: 30, height: 8), size: 6),
                 LayoutLine(id: "L1", text: "Page 2", bounds: CGRect(x: 10, y: 30, width: 30, height: 8), size: 6),
                 LayoutLine(id: "L2", text: "Summary", bounds: CGRect(x: 10, y: 50, width: 30, height: 8), size: 6)]
        let a = try parse(#"{"blocks":[{"role":"other","lines":["L0"]},{"role":"other","lines":["L1"]},{"role":"other","lines":["L2"]}]}"#, l)
        #expect(a.blocks.map(\.translate) == [false, true, true])
    }

    @Test func aContinuationWithOnlyChartsAfterItIsDanglingButOneWithABodyBlockLaterIsKept() throws {
        let dangling = try parse(#"{"blocks":[{"role":"body","lines":["L0"],"continues_next":true},{"role":"chart_title","lines":["L1"]},{"role":"running_head","lines":["L2"]}]}"#)
        #expect(!dangling.blocks[0].continuesNext && dangling.notes.contains(.danglingContinuation))
        let kept = try parse(#"{"blocks":[{"role":"body","lines":["L0"],"continues_next":true},{"role":"chart_title","lines":["L1"]},{"role":"body","lines":["L2"]}]}"#)
        #expect(kept.blocks[0].continuesNext)
    }

    @Test func aContinuationOnANonBodyBlockIsCleared() throws {
        let a = try parse(#"{"blocks":[{"role":"chart_title","lines":["L0"],"continues_next":true},{"role":"body","lines":["L1"]}]}"#)
        #expect(!a.blocks[0].continuesNext)
    }

    @Test func thePromptVersionWasRaisedSoOldSavedAnalysesAreNotReused() {
        #expect(VisionPrompt.version >= 2)
    }
}

struct FontProbeTests {
    private func makePDF(fonts: [(String, CGFloat, String)]) -> URL {
        let url = LayoutFixtures.tempURL("fonts.pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(url as CFURL, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        for (index, entry) in fonts.enumerated() {
            let font = CTFontCreateWithName(entry.0 as CFString, entry.1, nil)
            let string = NSAttributedString(string: entry.2, attributes: [.font: font as Any, .foregroundColor: CGColor(gray: 0, alpha: 1)])
            context.textPosition = CGPoint(x: 72, y: 700 - CGFloat(index) * 40)
            CTLineDraw(CTLineCreateWithAttributedString(string), context)
        }
        context.endPDFPage()
        context.closePDF()
        return url
    }

    @Test func theFontsOfThePdfSaySerifAndBoldPerLine() throws {
        let url = makePDF(fonts: [("Times-Roman", 12, "A serif body line of text"), ("Helvetica-Bold", 16, "A sans bold headline here"), ("Helvetica", 12, "A plain sans line of text")])
        let lines = PDFLayoutExtractor.lines(of: try #require(PDFDocument(url: url)?.page(at: 0)))
        let body = try #require(lines.first { $0.text.hasPrefix("A serif") })
        let head = try #require(lines.first { $0.text.hasPrefix("A sans bold") })
        let plain = try #require(lines.first { $0.text.hasPrefix("A plain") })
        #expect(body.fontSerif == true && body.fontBold == false)
        #expect(head.fontSerif == false && head.fontBold == true)
        #expect(plain.fontSerif == false && plain.fontBold == false)
    }

    @Test func nameAndDescriptorRulesDecideTheTraits() {
        #expect(PDFFontProbe.traits(name: "ABCDEF+Georgia-Bold", flags: nil, weight: nil) == .init(name: "Georgia-Bold", serif: true, bold: true))
        #expect(PDFFontProbe.traits(name: "Whatever", flags: 0x2, weight: nil).serif == true)
        #expect(PDFFontProbe.traits(name: "Whatever", flags: 0x0, weight: 700).bold)
        #expect(PDFFontProbe.traits(name: "Whatever", flags: nil, weight: nil).serif == nil)
    }

    @Test func thePlannerPrefersThePdfAndFallsBackToTheModel() {
        #expect(LayoutPlanner.fontKnown([true, true, nil]) == true)
        #expect(LayoutPlanner.fontKnown([false, false, true]) == false)
        #expect(LayoutPlanner.fontKnown([nil, nil, true]) == nil)
        #expect(LayoutPlanner.fontKnown([nil, nil]) == nil)
        var line = LayoutLine(id: "a", text: "Words of a line", bounds: CGRect(x: 50, y: 500, width: 200, height: 12), size: 10)
        line.fontSerif = true; line.fontBold = false
        let input = LayoutPageInput(pageNumber: 1, box: CGRect(x: 0, y: 0, width: 612, height: 792), lines: [line],
                                    blocks: [LayoutBlock(id: "b", lineIDs: ["a"], bold: true, serif: false)], translations: ["b": "一行文字"])
        let style = LayoutPlanner.plan(input, raster: nil).items[0].style
        #expect(style?.serif == true && style?.bold == false)
    }
}

struct SelfCheckReportTests {
    /// Two blocks whose lines sit in the same place: their frames overlap, which the self-check refuses.
    private func overlappingInput() -> (URL, LayoutPageInput) {
        let url = LayoutFixtures.tempURL("overlap.pdf")
        LayoutFixtures.make(into: url)
        let source = PDFLayoutExtractor.lines(of: PDFDocument(url: url)!.page(at: 0)!)
        let first = source.first { $0.text.hasPrefix("Thursday") } ?? source[3]
        var second = first
        second.id = "twin"
        let other = source.first { $0.text.hasPrefix("Analysts") } ?? source.last!
        let all = source + [second]
        let blocks = [LayoutBlock(id: "b1", lineIDs: [first.id]), LayoutBlock(id: "b2", lineIDs: ["twin"]), LayoutBlock(id: "b3", lineIDs: [other.id])]
        let input = LayoutPageInput(pageNumber: 1, box: LayoutFixtures.pageBox, lines: all, blocks: blocks,
                                    translations: ["b1": "星期四，正如市场普遍预期的那样。", "b2": "央行表示通胀回落的速度更慢。", "b3": "分析人士说这一决定显示央行想要更多证据。"])
        return (url, input)
    }

    @Test func withoutRepairAnOverlapKeepsThePageAndTheReportNamesTheBlocks() throws {
        let (url, input) = overlappingInput()
        var options = LayoutRenderOptions(); options.selfCheckRepairRounds = 0; options.rasterize = false
        let out = try PDFLayoutRenderer.render(source: url, pages: [input], options: options)
        guard case .original(.qualityCheckFailed(let issues)) = out.pages[0].status else { Issue.record("expected a failed self-check, got \(out.pages[0].status)"); return }
        #expect(issues.map(\.summary).contains { $0.hasPrefix("overlap(") })
        #expect(issues.flatMap(\.involvedIDs).allSatisfy { ["b1", "b2", "b3"].contains($0) })
    }

    @Test func withRepairTheBlockAtFaultStaysEnglishAndTheRestIsTranslated() throws {
        let (url, input) = overlappingInput()
        var options = LayoutRenderOptions(); options.rasterize = false
        let out = try PDFLayoutRenderer.render(source: url, pages: [input], options: options)
        #expect(out.pages[0].status == .translated)
        #expect(out.pages[0].items.filter { $0.status == .drawn }.map(\.id) == ["b3"])
        #expect(out.pages[0].items.contains { $0.status == .kept(.failedSelfCheck) })
    }

    @Test func theIssueSummariesAreIdsAndKindsOnly() {
        #expect(LayoutIssue.overlap(id: "b23", with: "b25").summary == "overlap(b23,b25)")
        #expect(LayoutIssue.overflow(id: "b1").involvedIDs == ["b1"])
        #expect(LayoutIssue.overlap(id: "a", with: "b").involvedIDs == ["a", "b"])
    }

    @Test func demotingAnItemTakesItsCoversAway() {
        var item = LayoutItem(id: "a", blockIDs: ["a"], role: .body, status: .drawn, source: "x", translation: "译", covers: [.zero], coverColors: [.nearBlack],
                              frames: [.zero], style: nil, usedHeights: [1], lineBounds: [.zero], originalSize: 10, minimumSize: 6)
        item.demote()
        #expect(item.status == .kept(.failedSelfCheck) && item.covers.isEmpty && item.frames.isEmpty && item.translation == nil)
    }
}

struct LeadingMarkWidthTests {
    @Test func aTinyTextRunOverlappingTheLineDoesNotMoveWhereTheWordsStart() throws {
        let url = LayoutFixtures.tempURL("mark.pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(url as CFURL, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        let font = CTFontCreateWithName("Helvetica" as CFString, 10, nil)
        let text = NSAttributedString(string: "\u{25B8} ports. Manufacturers said they would wait", attributes: [.font: font as Any])
        let line = CTLineCreateWithAttributedString(text)
        context.textPosition = CGPoint(x: 30, y: 500)
        CTLineDraw(line, context)
        // a separate, tiny run that sits on the same row further right, and must not be taken for the start of the words
        let tiny = NSAttributedString(string: "p", attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 2, nil) as Any])
        context.textPosition = CGPoint(x: 83.5, y: 501)
        CTLineDraw(CTLineCreateWithAttributedString(tiny), context)
        context.endPDFPage(); context.closePDF()

        let lines = PDFLayoutExtractor.lines(of: try #require(PDFDocument(url: url)?.page(at: 0)))
        let found = try #require(lines.first { $0.leadingMark != nil })
        let expected = 30 + CTLineGetOffsetForStringIndex(line, 2, nil)
        #expect(abs(found.bounds.minX - expected) < 3, "words start at \(found.bounds.minX), drawn at \(expected)")
        #expect(found.bounds.minX < 60)
    }

    @Test func theWidthIsProportionalToTheMeasuredPrefix() {
        let font = CTFontCreateWithName("Helvetica" as CFString, 10, nil)
        let text = NSAttributedString(string: "\u{25B8} words", attributes: [.font: font as Any])
        let whole = text.string
        let body = whole.index(whole.startIndex, offsetBy: 2)..<whole.endIndex
        let natural = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), nil, nil, nil)
        // PDFKit's box is wider than the font metrics say (different font substituted): the shift follows the box
        let shift = PDFLayoutExtractor.leadingWidth(attributed: text, whole: whole, body: body, bounds: CGRect(x: 0, y: 0, width: natural * 2, height: 10))
        let plain = PDFLayoutExtractor.leadingWidth(attributed: text, whole: whole, body: body, bounds: CGRect(x: 0, y: 0, width: natural, height: 10))
        #expect(abs(shift - 2 * plain) < 0.01 && plain > 0)
    }
}

struct ChartLabelSplitTests {
    private func line(_ id: String, y: CGFloat) -> LayoutLine {
        LayoutLine(id: id, text: "Label \(id)", bounds: CGRect(x: 40, y: y, width: 60, height: 8), size: 7)
    }

    @Test func labelsListedAlongAnAxisBecomeOneBlockEachButAWrappedLabelStaysWhole() {
        // three axis names a bar apart, and a two-line label (a wrapped line is 9 pt below the one before)
        let lines = ["a": line("a", y: 300), "b": line("b", y: 280), "c": line("c", y: 260), "w1": line("w1", y: 200), "w2": line("w2", y: 191)]
        let axis = LayoutBlock(id: "b1", role: .chartLabel, lineIDs: ["a", "c", "b"])
        let wrapped = LayoutBlock(id: "b2", role: .chartLabel, lineIDs: ["w1", "w2"])
        let body = LayoutBlock(id: "b3", role: .body, lineIDs: ["a", "b"])
        let out = LayoutPlanner.separatingChartLabels([axis, wrapped, body], lines: lines)
        #expect(out.map(\.id) == ["b1.1", "b1.2", "b1.3", "b2", "b3"])
        #expect(out.prefix(3).map(\.lineIDs) == [["a"], ["b"], ["c"]])
        #expect(out[3].lineIDs == ["w1", "w2"])
    }
}

struct ParagraphSpreadTests {
    private let rect = CGRect(x: 50, y: 500, width: 200, height: 100)
    private var base: LayoutTextStyle { LayoutTextStyle(serif: false, bold: false, size: 10, lineHeight: 13, color: .nearBlack, trailingMark: nil, trailingMarkColor: nil) }

    @Test func aShortTranslationGetsLooserLinesButNeverLooserThanTheCap() throws {
        let short = "这是一段很短的译文，只有两三行。"
        let tight = try #require(LayoutTypesetter.fit(text: short, rects: [rect], base: base, start: 10, floor: 7))
        let loose = try #require(LayoutTypesetter.fit(text: short, rects: [rect], base: base, start: 10, floor: 7, spread: true))
        #expect(loose.style.lineHeight > tight.style.lineHeight)
        #expect(loose.style.lineHeight <= 10 * LayoutTypesetter.loosestLineHeight + 0.001)
        #expect(loose.style.size == 10)
    }

    @Test func aTranslationThatFillsTheFrameKeepsItsTightSpacingAndSize() throws {
        let long = String(repeating: "这是一段很长的译文，要把框填满。", count: 24)
        let tight = try #require(LayoutTypesetter.fit(text: long, rects: [rect], base: base, start: 10, floor: 6))
        let loose = try #require(LayoutTypesetter.fit(text: long, rects: [rect], base: base, start: 10, floor: 6, spread: true))
        #expect(loose.style.lineHeight == tight.style.lineHeight && loose.style.size == tight.style.size)
    }
}

struct ChartTextExpansionTests {
    private func input(with extra: [LayoutLine] = []) -> (LayoutPageInput, LayoutLine) {
        let label = LayoutLine(id: "a", text: "Government debt", bounds: CGRect(x: 100, y: 500, width: 40, height: 7), size: 6)
        let page = LayoutPageInput(pageNumber: 1, box: CGRect(x: 0, y: 0, width: 600, height: 800), lines: [label] + extra,
                                   blocks: [LayoutBlock(id: "b", role: .chartLabel, lineIDs: ["a"])],
                                   translations: ["b": "政府债务占国内生产总值的比重"])
        return (page, label)
    }

    @Test func aChartLabelRunsOnIntoEmptySpaceInsteadOfShrinkingOrStayingEnglish() {
        let (page, _) = input()
        let item = LayoutPlanner.plan(page, raster: nil).items[0]
        #expect(item.status == .drawn && item.frames[0].width > 40)
        #expect(item.style!.size >= 5.5)
    }

    @Test func itNeverRunsIntoAnotherLine() {
        let neighbour = LayoutLine(id: "n", text: "Other label", bounds: CGRect(x: 144, y: 500, width: 40, height: 7), size: 6)
        let (page, label) = input(with: [neighbour])
        let frames = LayoutPlanner.expandedRight([label.bounds], excluding: ["a"], input: page, raster: nil, background: nil)
        #expect(frames[0].maxX <= 142 + 0.001)
    }
}
