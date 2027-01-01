import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import PeekTranCore

// The layout-preserving engine, on a page made by LayoutFixtures. No network, no model, no real magazine.

struct LayoutExtractionTests {
    @Test func linesCarryColourSizeAndMarks() {
        let (_, lines) = LayoutFixtures.makeSource()
        let title = lines.first { $0.text == "Markets Rally as" }
        #expect(title != nil)
        #expect(abs((title?.size ?? 0) - 28) < 0.6)
        #expect((title?.color.red ?? 0) > 0.8 && (title?.color.green ?? 1) < 0.2)

        // "▸ Read the full report online": the mark is split off and the box starts after it
        let bullet = lines.first { $0.text == LayoutFixtures.bullet }
        #expect(bullet?.leadingMark == "\u{25B8}")
        #expect((bullet?.bounds.minX ?? 0) > 54 + 5)
        // and it starts where the letter R starts, not a guess beyond it (a cover from there would cut into the R)
        let start = LayoutFixtures.bulletTextStart()
        #expect(abs((bullet?.bounds.minX ?? 0) - start) < 1.0, "\(bullet?.bounds.minX ?? 0) vs \(start)")

        // "… page 30 ■": the red mark is kept apart, with its colour
        let closing = lines.first { $0.text == LayoutFixtures.closing }
        #expect(closing?.trailingMark == "\u{25A0}")
        #expect((closing?.trailingMarkColor?.red ?? 0) > 0.8)
        #expect((closing?.color.red ?? 1) < 0.3)
    }

    /// The fallback used when PDFKit gives no word box: the mark and space measured in the line's font.
    @Test func theMeasuredFallbackWidthMatchesTheDrawnMark() {
        let font = CTFontCreateWithName("Helvetica" as CFString, 10, nil)
        let whole = "\u{25B8} " + LayoutFixtures.bullet
        let attributed = NSAttributedString(string: whole, attributes: [.font: font])
        let parts = PDFLayoutExtractor.split(whole)
        let width = PDFLayoutExtractor.measuredWidth(of: "\u{25B8}", in: attributed, whole: whole, body: parts.body, size: 10)
        #expect(abs(54 + width - LayoutFixtures.bulletTextStart()) < 0.5, "\(width)")
    }

    @Test func marksAreSplitOnlyAtTheEdges() {
        func parts(_ s: String) -> (String?, String, String?) {
            let r = PDFLayoutExtractor.split(s)
            return (r.leading, String(s[r.body]), r.trailing)
        }
        #expect(parts("■ Title ■") == ("■", "Title", "■"))
        #expect(parts("⏩ Next") == ("⏩", "Next", nil))
        #expect(parts("Plain words") == (nil, "Plain words", nil))
        #expect(parts("A ■ B") == (nil, "A ■ B", nil))
        #expect(parts("■").1 == "■")
    }
}

// Run one at a time: with concurrent runs the link-annotation check was seen to lose the annotation (PDFKit annotation state).
@Suite(.serialized) struct LayoutRenderingTests {
    func render(rasterize: Bool, permission: (@Sendable (String) -> FontEmbeddingPolicy.Permission)? = nil) throws
        -> (source: URL, lines: [LayoutLine], result: LayoutRenderResult) {
        let (url, lines) = LayoutFixtures.makeSource()
        var options = LayoutRenderOptions()
        options.rasterize = rasterize
        if let permission { options.fontPermission = permission }
        return (url, lines, try PDFLayoutRenderer.render(source: url, pages: [LayoutFixtures.page(lines)], options: options))
    }

    func item(_ id: String, _ result: LayoutRenderResult) -> LayoutItem { result.pages[0].items.first { $0.id == id }! }

    func text(of data: Data) -> String { PDFDocument(data: data)!.page(at: 0)!.string ?? "" }

    @Test(arguments: [false, true]) func everyTranslatedBlockIsChineseAndNothingOverflowsOrOverlaps(rasterize: Bool) throws {
        let (_, lines, out) = try render(rasterize: rasterize)
        #expect(out.pages[0].status == .translated)
        let plan = LayoutPlan(pageNumber: 1, box: LayoutFixtures.pageBox, items: out.pages[0].items, untouchedBounds: [])
        #expect(LayoutQualityChecker.check(plan: plan, blocks: LayoutFixtures.blocks(lines).blocks).isEmpty)

        let drawn = Set(["head", "title", "p1", "p2", "p3", "ctitle", "c1", "c2", "c3", "bullet", "closing"])
        #expect(Set(out.pages[0].items.filter { $0.status == .drawn }.map(\.id)) == drawn)

        // read the output back: each drawn block's Chinese is in the text layer, inside its own frames
        let page = PDFDocument(data: out.data)!.page(at: 0)!
        let string = page.string ?? ""
        for word in ["每周评论", "利率保持不变", "中央银行周四", "第一句", "分析人士", "图3", "德国", "西班牙", "在线阅读", "后续阅读"] {
            #expect(string.contains(word), "\(word)")
        }
        for it in out.pages[0].items where it.status == .drawn {
            guard let t = it.translation, let style = it.style else { continue }
            let found = PDFDocument(data: out.data)!.findString(String(t.prefix(4)), withOptions: []).first
            let box = found?.bounds(for: page) ?? .null
            let allowed = it.frames.reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -2, dy: -(style.size * 0.4 + 2))
            #expect(allowed.contains(box), "\(it.id) \(box) outside \(allowed)")
        }
    }

    @Test func untouchedBlocksAreTheSameAsOnTheOriginalPage() throws {
        let (url, _, out) = try render(rasterize: false)
        let before = LayoutFixtures.raster(of: url), after = LayoutFixtures.raster(of: out.data)
        // the page number (translate=false), the gradient panel and the photo (busy background), the tiny label (too small)
        let kept = ["num", "grad", "photo", "tiny"]
        for id in kept {
            let item = item(id, out)
            #expect(item.status != .drawn, "\(id)")
            for box in item.lineBounds { #expect(LayoutFixtures.difference(before, after, in: box.insetBy(dx: -3, dy: -3)) < 0.5, "\(id)") }
        }
        #expect(item("num", out).status == .kept(.notTranslatable))
        #expect(item("grad", out).status == .kept(.busyBackground))
        #expect(item("photo", out).status == .kept(.busyBackground))
        #expect(item("tiny", out).status == .kept(.belowMinimumSize))
        // and the English of those is still in the text layer
        let string = text(of: out.data)
        #expect(string.contains(LayoutFixtures.gradientLine) && string.contains(LayoutFixtures.photoLine))
        #expect(string.contains(LayoutFixtures.tinyLabel) && string.contains(LayoutFixtures.pageNumber))
    }

    @Test(arguments: [false, true]) func theCoverMatchesTheGreyPlateToTwoLevels(rasterize: Bool) throws {
        let (url, _, out) = try render(rasterize: rasterize)
        let before = LayoutFixtures.raster(of: url), after = LayoutFixtures.raster(of: out.data)
        // a spot of the plate that carries no text, as the reference
        let reference = before.pixel(atX: 280, y: 310)
        for id in ["ctitle", "c1", "c2", "c3"] {
            for cover in item(id, out).covers {
                // the right end of the cover is beyond the set text and shows only the cover
                let pixel = after.pixel(atX: cover.maxX - 0.4, y: cover.midY)
                for (got, want) in [(pixel.0, reference.0), (pixel.1, reference.1), (pixel.2, reference.2)] {
                    #expect(abs(Int(got) - Int(want)) <= (rasterize ? 3 : 2), "\(id) \(pixel) vs \(reference)")
                }
            }
        }
    }

    @Test func theCoverOfABulletLineStopsBeforeTheFirstLetter() throws {
        let (_, _, out) = try render(rasterize: false)
        let cover = item("bullet", out).covers[0]
        let start = LayoutFixtures.bulletTextStart()
        // the cover (which is the line box plus 1 pt) reaches the R, and not past it
        #expect(cover.minX <= start, "\(cover.minX) > \(start)")
        #expect(cover.minX > 54 + 3, "the mark itself must stay")
    }

    @Test(arguments: [false, true]) func aLinkBorderRoundACoveredLineDoesNotShowBelowTheCover(rasterize: Bool) throws {
        let (url, lines, link) = LayoutFixtures.makeWithLink()
        // the source does show the border (so the check below can fail); read before anything is rendered
        let source = LayoutFixtures.raster(of: url, scale: 4)
        let sample = source.pixel(atX: link.midX, y: link.minY)
        #expect(Int(sample.1) > Int(sample.0) + 60, "source border pixel \(sample)")
        var options = LayoutRenderOptions()
        options.rasterize = rasterize
        let out = try PDFLayoutRenderer.render(source: url, pages: [LayoutFixtures.page(lines)], options: options)
        #expect(out.pages[0].status == .translated)
        let after = LayoutFixtures.raster(of: out.data, scale: 4)
        var greenPixels = 0
        var x = link.minX + 2
        while x < link.maxX - 2 {
            for y in [link.minY, link.maxY] {
                let p = after.pixel(atX: x, y: y)
                if Int(p.1) > Int(p.0) + 60 && Int(p.1) > Int(p.2) + 60 { greenPixels += 1 }
            }
            x += 0.5
        }
        #expect(greenPixels == 0, "\(greenPixels) green pixels of the link border remain")
    }

    @Test func coversAreNotDrawnForBlocksThatKeepTheirEnglish() throws {
        let (_, _, out) = try render(rasterize: false)
        for it in out.pages[0].items where it.status != .drawn { #expect(it.covers.isEmpty && it.frames.isEmpty) }
    }

    @Test func rasterisedPagesCarryOnlyTheChineseInTheirTextLayer() throws {
        let raster = try render(rasterize: true)
        let vector = try render(rasterize: false)
        let rasterText = text(of: raster.result.data), vectorText = text(of: vector.result.data)
        #expect(!rasterText.contains("central bank") && !rasterText.contains("Markets Rally") && !rasterText.contains("Germany"))
        #expect(rasterText.contains("中央银行周四"))
        #expect(vectorText.contains("central bank") && vectorText.contains("中央银行周四"))

        let plan = LayoutPlan(pageNumber: 1, box: LayoutFixtures.pageBox, items: raster.result.pages[0].items, untouchedBounds: [])
        #expect(LayoutQualityChecker.residualEnglish(in: rasterText, plan: plan).isEmpty)
        #expect(!LayoutQualityChecker.residualEnglish(in: vectorText, plan: plan).isEmpty)
        // what was left alone is in the picture, not lost (the gradient panel; noise would not survive JPEG)
        let before = LayoutFixtures.raster(of: raster.source), after = LayoutFixtures.raster(of: raster.result.data)
        #expect(LayoutFixtures.difference(before, after, in: CGRect(x: 318, y: 300, width: 240, height: 120)) < 6)
        // measured, for the report: size of one rasterised page at 200 dpi
        print("layout fixture sizes: vector \(vector.result.data.count) bytes, rasterised \(raster.result.data.count) bytes")
        #expect(raster.result.data.count < 1_500_000)
    }

    @Test func aParagraphContinuingInTheNextColumnFlowsThroughBothFrames() throws {
        let (_, _, out) = try render(rasterize: true)
        let p2 = item("p2", out)
        #expect(p2.blockIDs == ["p2", "p2b"] && p2.frames.count == 2)
        #expect(p2.frames[0].minX < 100 && p2.frames[1].minX > 300)
        #expect(p2.usedHeights.count == 2 && p2.usedHeights.allSatisfy { $0 > 0 })
        let document = PDFDocument(data: out.data)!
        let page = document.page(at: 0)!
        // (rasterised, so the text layer holds only the Chinese) the lines set inside the first frame, then those inside the second, read top to bottom, are the translation in order
        let lines = page.selection(for: page.bounds(for: .cropBox))!.selectionsByLine()
        func setText(in frame: CGRect) -> String {
            let region = frame.insetBy(dx: -2, dy: -4)
            return lines.map { (text: $0.string ?? "", bounds: $0.bounds(for: page)) }
                .filter { region.contains(CGPoint(x: $0.bounds.midX, y: $0.bounds.midY)) }
                .sorted { $0.bounds.midY > $1.bounds.midY }.map(\.text).joined()
        }
        let strip = { (s: String) in s.filter { !$0.isWhitespace } }
        let left = strip(setText(in: p2.frames[0])), right = strip(setText(in: p2.frames[1]))
        #expect(!left.isEmpty && !right.isEmpty)
        #expect(left + right == strip(p2.translation!), "\(left) | \(right)")
        #expect(left.hasPrefix("第一句") && right.hasSuffix("调整政策。"))
        // the continuation block's English was covered too
        #expect(p2.covers.count == LayoutFixtures.col1P2.count + LayoutFixtures.col2Rest.count)
    }

    @Test func thePageStaysAsItWasWhenNothingCanBeTranslated() throws {
        let (url, lines) = LayoutFixtures.makeSource()
        var input = LayoutFixtures.page(lines)
        input.translations = [:]
        let out = try PDFLayoutRenderer.render(source: url, pages: [input])
        #expect(out.pages[0].status == .original(.nothingToTranslate))
        #expect(out.pages[0].items.allSatisfy { $0.status != .drawn })
        #expect(LayoutFixtures.difference(LayoutFixtures.raster(of: url), LayoutFixtures.raster(of: out.data), in: LayoutFixtures.pageBox) < 0.01)
        // a page given without blocks is copied, too
        input.blocks = []
        #expect(try PDFLayoutRenderer.render(source: url, pages: [input]).pages[0].status == .original(.nothingToTranslate))
    }

    @Test func missingOrUnchangedTranslationsKeepTheEnglish() throws {
        let (url, lines) = LayoutFixtures.makeSource()
        var input = LayoutFixtures.page(lines)
        input.translations["p3"] = nil
        input.translations["c1"] = "Germany"
        input.translations["c2"] = "   "
        let out = try PDFLayoutRenderer.render(source: url, pages: [input])
        for id in ["p3", "c1", "c2"] { #expect(out.pages[0].items.first { $0.id == id }?.status == .kept(.missingTranslation), "\(id)") }
        #expect(out.pages[0].items.first { $0.id == "p1" }?.status == .drawn)
    }

    @Test func aFontThatMayNotBeEmbeddedMeansNoTextLayer() throws {
        let out = try render(rasterize: false) { _ in .restricted }
        #expect(out.result.textLayerOmitted)
        #expect(out.result.pages[0].status == .translated)
        let string = text(of: out.result.data)
        #expect(!string.contains("中央银行") && !string.contains("central bank"))
        // the Chinese is in the picture
        let before = LayoutFixtures.raster(of: out.source), after = LayoutFixtures.raster(of: out.result.data)
        let p1 = item("p1", out.result).frames[0]
        #expect(LayoutFixtures.difference(before, after, in: p1) > 10)
        #expect(!(try Self.embeddedFontNames(out.result.data)).contains { $0.contains("PingFang") || $0.contains("Songti") })
    }

    @Test func thePdfWeWriteNamesTheChineseFontsItCarries() throws {
        let out = try render(rasterize: false)
        #expect(!out.result.textLayerOmitted)
        let names = try Self.embeddedFontNames(out.result.data)
        #expect(names.contains { $0.contains("PingFang") }, "\(names)")
        #expect(names.contains { $0.contains("Songti") }, "\(names)")
    }

    /// Base font names in the raw PDF (subset tags look like `ABCDEF+PingFangSC-Regular`).
    static func embeddedFontNames(_ data: Data) throws -> [String] {
        let text = String(decoding: data, as: UTF8.self)
        var names: [String] = []
        var rest = text[...]
        while let r = rest.range(of: "/FontName /") {
            rest = rest[r.upperBound...]
            names.append(String(rest.prefix { !$0.isWhitespace && $0 != "/" && $0 != ">" }))
        }
        return names
    }
}

struct FontEmbeddingPolicyTests {
    @Test func fsTypeBitsAreRead() {
        #expect(FontEmbeddingPolicy.permission(fsType: 0) == .installable)
        #expect(FontEmbeddingPolicy.permission(fsType: 0x0004) == .previewAndPrint)
        #expect(FontEmbeddingPolicy.permission(fsType: 0x0008) == .editable)
        #expect(FontEmbeddingPolicy.permission(fsType: 0x0002) == .restricted)
        #expect(FontEmbeddingPolicy.permission(fsType: 0x0002 | 0x0008) == .restricted)
        #expect(FontEmbeddingPolicy.permission(fsType: 0x0200) == .bitmapsOnly)
        #expect(FontEmbeddingPolicy.permission(fsType: 0x0100 | 0x0004) == .noSubsetting)
        #expect(FontEmbeddingPolicy.Permission.previewAndPrint.allowsEmbeddingForReading)
        #expect(!FontEmbeddingPolicy.Permission.restricted.allowsEmbeddingForReading)
        #expect(!FontEmbeddingPolicy.Permission.unknown.allowsEmbeddingForReading)
    }

    /// The finding for decision 9, on the macOS running the tests: PingFang SC allows embedding for viewing and
    /// printing (fsType 0x0004), Songti SC allows editable embedding (0x0008). Neither forbids subsetting.
    @Test func theSystemChineseFontsMayBeEmbeddedForReading() {
        for name in [LayoutTypesetter.sansRegular, LayoutTypesetter.sansBold, LayoutTypesetter.serifRegular, LayoutTypesetter.serifBold] {
            let permission = FontEmbeddingPolicy.permission(forFontNamed: name)
            #expect(permission.allowsEmbeddingForReading, "\(name): \(permission)")
        }
        #expect(FontEmbeddingPolicy.permission(forFontNamed: LayoutTypesetter.sansRegular) == .previewAndPrint)
        #expect(FontEmbeddingPolicy.permission(forFontNamed: LayoutTypesetter.serifRegular) == .editable)
    }
}

struct LayoutCheckerTests {
    func item(_ id: String, frame: CGRect, used: CGFloat, size: CGFloat = 10, lines: [CGRect]? = nil, status: LayoutItem.Status = .drawn,
              covers: [CGRect]? = nil, minimum: CGFloat = 7.5) -> LayoutItem {
        let style = LayoutTextStyle(serif: false, bold: false, size: size, lineHeight: size * 1.3, color: .nearBlack)
        return LayoutItem(id: id, blockIDs: [id], role: .body, status: status, source: "English words here", translation: "中文",
                          covers: covers ?? [frame], coverColors: [.nearBlack], frames: [frame], style: style, usedHeights: [used],
                          lineBounds: lines ?? [frame], originalSize: 10, minimumSize: minimum)
    }

    let box = CGRect(x: 0, y: 0, width: 600, height: 800)

    func issues(_ items: [LayoutItem], untouched: [CGRect] = []) -> [LayoutIssue] {
        let blocks = items.map { LayoutBlock(id: $0.id, lineIDs: []) }
        return LayoutQualityChecker.check(plan: LayoutPlan(pageNumber: 1, box: box, items: items, untouchedBounds: untouched), blocks: blocks)
    }

    @Test func aCleanPagePasses() {
        let a = item("a", frame: CGRect(x: 50, y: 600, width: 200, height: 60), used: 52)
        let b = item("b", frame: CGRect(x: 300, y: 600, width: 200, height: 60), used: 60)
        #expect(issues([a, b]).isEmpty)
    }

    @Test func overflowIsTextTallerThanItsFrame() {
        let a = item("a", frame: CGRect(x: 50, y: 600, width: 200, height: 40), used: 42)   // within the descent allowance
        #expect(issues([a]).isEmpty)
        let b = item("b", frame: CGRect(x: 50, y: 600, width: 200, height: 40), used: 60)
        #expect(issues([b]).contains(.overflow(id: "b")))
    }

    @Test func overlapIsTextBoxesThatShareArea() {
        let a = item("a", frame: CGRect(x: 50, y: 600, width: 200, height: 60), used: 60)
        let b = item("b", frame: CGRect(x: 120, y: 630, width: 200, height: 60), used: 60)
        #expect(issues([a, b]).contains(.overlap(id: "a", with: "b")))
        // boxes that only touch along an edge are not overlapping
        let c = item("c", frame: CGRect(x: 50, y: 660, width: 200, height: 60), used: 60)
        #expect(!issues([a, c]).contains(.overlap(id: "a", with: "c")))
    }

    @Test func textSetOnEnglishThatStaysIsAnOverlap() {
        let a = item("a", frame: CGRect(x: 50, y: 600, width: 200, height: 60), used: 60)
        let keptLine = CGRect(x: 60, y: 620, width: 100, height: 10)
        #expect(issues([a], untouched: [keptLine]).contains(.overlap(id: "a", with: "untouched")))
        let kept = item("k", frame: .zero, used: 0, lines: [keptLine], status: .kept(.notTranslatable), covers: [])
        #expect(issues([a, kept]).contains(.overlap(id: "a", with: "k")))
    }

    @Test func aCoverMayNotHideEnglishThatStaysNorLeaveThePage() {
        let a = item("a", frame: CGRect(x: 50, y: 600, width: 200, height: 20), used: 20, covers: [CGRect(x: 50, y: 590, width: 200, height: 40)])
        #expect(issues([a], untouched: [CGRect(x: 60, y: 595, width: 100, height: 10)]).contains(.coverOfKeptText(id: "a")))
        let off = item("b", frame: CGRect(x: 590, y: 600, width: 20, height: 20), used: 20, covers: [CGRect(x: 590, y: 600, width: 30, height: 20)])
        #expect(issues([off]).contains(.coverOutsidePage(id: "b")))
    }

    @Test func sizeBelowTheFloorAndMissingBlocksAreReported() {
        let a = item("a", frame: CGRect(x: 50, y: 600, width: 200, height: 60), used: 20, size: 6, minimum: 7.5)
        #expect(issues([a]).contains(.belowMinimumSize(id: "a")))
        let plan = LayoutPlan(pageNumber: 1, box: box, items: [], untouchedBounds: [])
        #expect(LayoutQualityChecker.check(plan: plan, blocks: [LayoutBlock(id: "x", lineIDs: [])]) == [.untranslated(id: "x")])
        #expect(LayoutQualityChecker.check(plan: plan, blocks: [LayoutBlock(id: "x", lineIDs: [], translate: false)]).isEmpty)
    }
}

struct LayoutPlannerTests {
    @Test func roleDecidesTheSmallestSize() {
        #expect(LayoutRole.body.minimumScale == 0.75 && LayoutRole.headline.minimumScale == 0.75)
        #expect(LayoutRole.chartLabel.minimumScale == 0.7 && LayoutRole.chartLabel.minimumPoints == 5.5)
        #expect(LayoutRole.sourceNote.isChartText && !LayoutRole.caption.isChartText)
    }

    @Test func aBlockThatCannotFitAtTheFloorIsNeitherCoveredNorDrawn() {
        let line = LayoutLine(id: "a", text: "Some label", bounds: CGRect(x: 50, y: 500, width: 40, height: 8), size: 7)
        let input = LayoutPageInput(pageNumber: 1, box: CGRect(x: 0, y: 0, width: 600, height: 800), lines: [line],
                                    blocks: [LayoutBlock(id: "b", role: .chartLabel, lineIDs: ["a"])],
                                    translations: ["b": "这是一个非常非常长的中文标签，在这么窄的框里根本放不下"])
        let plan = LayoutPlanner.plan(input, raster: nil)
        #expect(plan.items[0].status == .kept(.belowMinimumSize))
        #expect(plan.items[0].covers.isEmpty && plan.items[0].frames.isEmpty)
    }

    @Test func linesNoBlockClaimsStayUntouchedAndUnknownIdsAreDropped() {
        let a = LayoutLine(id: "a", text: "Claimed line", bounds: CGRect(x: 50, y: 500, width: 200, height: 12), size: 10)
        let b = LayoutLine(id: "b", text: "Loose line", bounds: CGRect(x: 50, y: 400, width: 200, height: 12), size: 10)
        let input = LayoutPageInput(pageNumber: 1, box: CGRect(x: 0, y: 0, width: 600, height: 800), lines: [a, b],
                                    blocks: [LayoutBlock(id: "x", lineIDs: ["a", "nope", "a"]), LayoutBlock(id: "y", lineIDs: ["nope"])],
                                    translations: ["x": "被认领的一行", "y": "空"])
        let plan = LayoutPlanner.plan(input, raster: nil)
        #expect(plan.items[0].status == .drawn && plan.items[0].covers.count == 1)
        #expect(plan.items[1].status == .kept(.unknownLines))
        #expect(plan.untouchedBounds == [b.bounds])
    }

    @Test func sidewaysTextIsNeverTranslated() {
        let line = LayoutLine(id: "a", text: "Down the margin", bounds: CGRect(x: 10, y: 100, width: 10, height: 120), size: 8)
        let input = LayoutPageInput(pageNumber: 1, box: CGRect(x: 0, y: 0, width: 600, height: 800), lines: [line],
                                    blocks: [LayoutBlock(id: "b", lineIDs: ["a"])], translations: ["b": "沿着边缘"])
        #expect(LayoutPlanner.plan(input, raster: nil).items[0].status == .kept(.sidewaysText))
    }
}

struct PixelRasterTests {
    @Test func theBackgroundIsTheExactColourNotABucketMedian() {
        // a 40x20 pt area of grey 0.83 (212/255) with a dark word on it
        let box = CGRect(x: 0, y: 0, width: 100, height: 60)
        let raster = PixelRaster(box: box, scale: 2) { c in
            c.setFillColor(CGColor(gray: 0.83, alpha: 1)); c.fill(CGRect(x: 10, y: 10, width: 80, height: 40))
            c.setFillColor(CGColor(gray: 0, alpha: 1)); c.fill(CGRect(x: 30, y: 25, width: 20, height: 8))
        }!
        let background = raster.background(around: CGRect(x: 28, y: 23, width: 24, height: 12))
        let want = raster.pixel(atX: 12, y: 12)
        #expect(abs(background.color.red * 255 - Double(want.0)) < 0.5)
        #expect(background.dominance > 0.95)
    }

    @Test func aPatternedBackgroundIsNotCoveredButAPaperGrainIs() {
        let box = CGRect(x: 0, y: 0, width: 200, height: 200)
        func raster(_ grays: [CGFloat]) -> PixelRaster {
            PixelRaster(box: box, scale: 2) { c in
                for x in 0..<100 {
                    for y in 0..<100 {
                        c.setFillColor(CGColor(gray: grays[(x * 7 + y * 13 + x * y) % grays.count], alpha: 1))
                        c.fill(CGRect(x: x * 2, y: y * 2, width: 2, height: 2))
                    }
                }
            }!
        }
        let rect = CGRect(x: 50, y: 90, width: 100, height: 14)
        #expect(raster([0.1, 0.35, 0.6, 0.85]).coverColor(around: rect, ignoring: []) == nil)
        let grain = raster([0.86, 0.88, 0.9, 0.92]).coverColor(around: rect, ignoring: [])
        #expect(grain.map { abs($0.red - 0.89) < 0.04 } == true)
    }

    @Test func theLettersOfTheNextLineAreNotTheBackground() {
        let box = CGRect(x: 0, y: 0, width: 100, height: 60)
        let neighbour = CGRect(x: 10, y: 33, width: 80, height: 10)
        let raster = PixelRaster(box: box, scale: 2) { c in
            c.setFillColor(CGColor(gray: 0, alpha: 1)); c.fill(neighbour)
        }!
        let rect = CGRect(x: 10, y: 22, width: 80, height: 10)
        #expect(raster.background(around: rect).dominance < 0.6)
        #expect(raster.background(around: rect, ignoring: [neighbour]).dominance > 0.95)
    }
}
