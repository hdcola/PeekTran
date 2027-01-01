import AppKit
import CoreGraphics
import CoreText
import Foundation
import PDFKit
@testable import PeekTranCore

/// A magazine-like page made with Core Graphics (no real magazine is in the repository): a red headline,
/// two columns with one paragraph running from the first into the second, a grey chart plate, a gradient
/// panel, a noisy "photo" with text on it, a line with a bullet mark and one with a closing mark, a running head
/// and a page number. The texts are known, so tests find lines by them.
enum LayoutFixtures {
    static let pageBox = CGRect(x: 0, y: 0, width: 612, height: 792)
    static let plateGray: CGFloat = 0.83

    static let runningHead = "THE WEEKLY REVIEW | MARCH 2027"
    static let headline = ["Markets Rally as", "Rates Hold Steady"]
    static let col1P1 = ["The central bank left its key rate unchanged on", "Thursday, as widely expected, and said that", "inflation was moving back toward its target", "more slowly than officials had hoped earlier", "in the year."]
    static let col1P2 = ["Investors, who had priced in a cut by the summer,", "pushed stock indexes to record highs after the", "announcement, while bond yields fell sharply", "across the whole range of maturities, and the", "currency weakened against most of its peers,"]
    static let col2Rest = ["which helped exporters but raised the cost of", "imported fuel and food for households."]
    static let col2P3 = ["Analysts said the decision showed a central bank", "that wants more evidence before it acts, and", "that is willing to let markets wait for it to", "make up its mind about the next step."]
    static let chartTitle = "Chart 3: Share of exports"
    static let chartLabels = ["Germany", "France", "Spain"]
    static let tinyLabel = "Gov. debt"
    static let gradientLine = "Gradient panel headline text"
    static let photoLine = "Text set over a photograph"
    static let bullet = "Read the full report online"
    static let closing = "Further reading follows on page 30"
    static let pageNumber = "19"

    static func make(into url: URL) {
        var box = pageBox
        let context = CGContext(url as CFURL, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(box)

        func text(_ string: String, x: CGFloat, y: CGFloat, font name: String = "Times-Roman", size: CGFloat = 10,
                  color: CGColor = CGColor(gray: 0.1, alpha: 1)) {
            let attributed = NSAttributedString(string: string, attributes: [
                .font: CTFontCreateWithName(name as CFString, size, nil),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            ])
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
        }
        let red = CGColor(red: 0.89, green: 0, blue: 0.06, alpha: 1)

        text(runningHead, x: 54, y: 760, font: "Helvetica", size: 8, color: CGColor(gray: 0.4, alpha: 1))
        for (i, line) in headline.enumerated() { text(line, x: 54, y: 712 - CGFloat(i) * 32, font: "Helvetica-Bold", size: 28, color: red) }

        func column(_ lines: [String], x: CGFloat, top: CGFloat) -> CGFloat {
            var y = top
            for line in lines { text(line, x: x, y: y); y -= 13.2 }
            return y
        }
        var y = column(col1P1, x: 54, top: 620) - 13.2
        _ = column(col1P2, x: 54, top: y)
        y = column(col2Rest, x: 318, top: 620) - 13.2
        _ = column(col2P3, x: 318, top: y)

        // grey chart plate with a title and labels
        context.setFillColor(CGColor(gray: plateGray, alpha: 1)); context.fill(CGRect(x: 54, y: 300, width: 240, height: 120))
        text(chartTitle, x: 62, y: 400, font: "Helvetica-Bold", size: 9)
        for (i, label) in chartLabels.enumerated() { text(label, x: 62, y: 370 - CGFloat(i) * 22, font: "Helvetica", size: 7) }
        text(tinyLabel, x: 200, y: 318, font: "Helvetica", size: 6)

        // gradient panel
        let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                  colors: [CGColor(red: 0.1, green: 0.2, blue: 0.6, alpha: 1), CGColor(red: 0.9, green: 0.95, blue: 1, alpha: 1)] as CFArray,
                                  locations: [0, 1])!
        context.saveGState()
        context.clip(to: CGRect(x: 318, y: 300, width: 240, height: 120))
        context.drawLinearGradient(gradient, start: CGPoint(x: 318, y: 300), end: CGPoint(x: 318, y: 420), options: [])
        context.restoreGState()
        text(gradientLine, x: 330, y: 355, font: "Helvetica-Bold", size: 12, color: CGColor(gray: 0.05, alpha: 1))

        // a "photograph": noise
        let (w, h) = (240, 80)
        var pixels = [UInt8](repeating: 255, count: w * h * 4)
        var seed: UInt32 = 12345
        for i in 0..<(w * h) {
            seed = seed &* 1664525 &+ 1013904223
            pixels[i * 4] = UInt8(truncatingIfNeeded: seed >> 8); pixels[i * 4 + 1] = UInt8(truncatingIfNeeded: seed >> 16); pixels[i * 4 + 2] = UInt8(truncatingIfNeeded: seed >> 24)
        }
        let photo = pixels.withUnsafeMutableBytes { raw in
            CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
        }
        context.draw(photo, in: CGRect(x: 318, y: 200, width: 240, height: 80))
        text(photoLine, x: 330, y: 235, font: "Helvetica-Bold", size: 12, color: CGColor(gray: 1, alpha: 1))

        // a bullet line and a line closed with a red mark
        text("\u{25B8} " + bullet, x: 54, y: 160, font: "Helvetica", size: 10)
        let closingLine = NSMutableAttributedString(string: closing + " ", attributes: [
            .font: CTFontCreateWithName("Times-Roman" as CFString, 10, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.1, alpha: 1),
        ])
        closingLine.append(NSAttributedString(string: "\u{25A0}", attributes: [
            .font: CTFontCreateWithName("Helvetica" as CFString, 8, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): red,
        ]))
        context.textPosition = CGPoint(x: 54, y: 120)
        CTLineDraw(CTLineCreateWithAttributedString(closingLine), context)

        text(pageNumber, x: 300, y: 40, font: "Helvetica", size: 9)
        context.endPDFPage()
        context.closePDF()
    }

    /// The fixture with a green-bordered link round one body line, as hyperref draws citations.
    static let linkedLine = col1P2[0]
    static func makeWithLink() -> (url: URL, lines: [LayoutLine], link: CGRect) {
        let (url, lines) = makeSource()
        let document = PDFDocument(url: url)!
        let page = document.page(at: 0)!
        let line = lines.first { $0.text == linkedLine }!
        let link = line.bounds.insetBy(dx: -1, dy: -2.5)
        // the way hyperref writes a citation link: /Border [0 0 1], /C [0 1 0]
        let annotation = PDFAnnotation(bounds: link, forType: .link, withProperties: nil)
        let border = PDFBorder()
        border.lineWidth = 1
        annotation.border = border
        annotation.color = NSColor(red: 0, green: 1, blue: 0, alpha: 1)
        annotation.url = URL(string: "https://example.com/ref")
        annotation.shouldDisplay = true
        annotation.shouldPrint = true
        page.addAnnotation(annotation)
        document.write(to: url)
        return (url, lines, link)
    }

    /// Where the words after a leading mark really start: the offset of that character in the line as it was drawn.
    static func bulletTextStart() -> CGFloat {
        let font = CTFontCreateWithName("Helvetica" as CFString, 10, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\u{25B8} " + bullet, attributes: [.font: font]))
        return 54 + CTLineGetOffsetForStringIndex(line, 2, nil)
    }

    static func tempURL(_ name: String = "layout.pdf") -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("peektran-layout-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(name)
    }

    /// The fixture page and the lines PDFKit reports for it.
    static func makeSource() -> (url: URL, lines: [LayoutLine]) {
        let url = tempURL()
        make(into: url)
        let page = PDFDocument(url: url)!.page(at: 0)!
        return (url, PDFLayoutExtractor.lines(of: page))
    }

    static func ids(_ texts: [String], in lines: [LayoutLine]) -> [String] {
        texts.compactMap { t in lines.first { $0.text == t }?.id }
    }

    /// Blocks, translations: every kind of thing on the page, with hand-written Chinese.
    static func blocks(_ lines: [LayoutLine]) -> (blocks: [LayoutBlock], translations: [String: String]) {
        func block(_ id: String, _ role: LayoutRole, _ texts: [String], bold: Bool = false, serif: Bool = false,
                   translate: Bool = true, continues: Bool = false) -> LayoutBlock {
            LayoutBlock(id: id, role: role, lineIDs: ids(texts, in: lines), bold: bold, serif: serif, translate: translate, continuesNext: continues)
        }
        let blocks = [
            block("head", .runningHead, [runningHead]),
            block("title", .headline, headline, bold: true),
            block("p1", .body, col1P1, serif: true),
            block("p2", .body, col1P2, serif: true, continues: true),
            block("p2b", .body, col2Rest, serif: true),
            block("p3", .body, col2P3, serif: true),
            block("ctitle", .chartTitle, [chartTitle], bold: true),
            block("c1", .chartLabel, [chartLabels[0]]), block("c2", .chartLabel, [chartLabels[1]]), block("c3", .chartLabel, [chartLabels[2]]),
            block("tiny", .chartLabel, [tinyLabel]),
            block("grad", .subhead, [gradientLine], bold: true),
            block("photo", .subhead, [photoLine], bold: true),
            block("bullet", .body, [bullet]),
            block("closing", .body, [closing]),
            block("num", .pageNumber, [pageNumber], translate: false),
        ]
        let translations = [
            "head": "每周评论 | 2027年3月",
            "title": "利率保持不变，市场上涨",
            "p1": "中央银行周四按市场普遍预期维持关键利率不变，并表示通胀正在向目标回落，但速度比官员们年初所希望的要慢一些。",
            "p2": "第一句：原本预计夏季前降息的投资者在消息公布后将股指推至纪录高位。第二句：各期限债券收益率大幅下降。第三句：货币对大多数主要货币走弱。第四句：这有利于出口商。第五句：但也提高了家庭进口燃料和食品的成本。第六句：官员们表示，他们将继续密切关注数据，并在必要时调整政策。",
            "p3": "分析人士说，这一决定表明央行希望在采取行动前获得更多证据，并愿意让市场等待它对下一步作出决定。",
            "ctitle": "图3：出口份额",
            "c1": "德国", "c2": "法国", "c3": "西班牙",
            "tiny": "政府债务占国内生产总值的比重（百分比）",
            "grad": "渐变面板标题文字",
            "photo": "照片上的文字",
            "bullet": "在线阅读完整报告",
            "closing": "后续阅读见第30页",
        ]
        return (blocks, translations)
    }

    static func page(_ lines: [LayoutLine]) -> LayoutPageInput {
        let (blocks, translations) = blocks(lines)
        return LayoutPageInput(pageNumber: 1, box: pageBox, lines: lines, blocks: blocks, translations: translations)
    }

    // MARK: reading the output back

    static func raster(of url: URL, scale: CGFloat = 2) -> PixelRaster {
        let page = PDFDocument(url: url)!.page(at: 0)!
        return PixelRaster(box: page.bounds(for: .cropBox), scale: scale) { page.draw(with: .cropBox, to: $0) }!
    }

    static func raster(of data: Data, scale: CGFloat = 2) -> PixelRaster {
        let page = PDFDocument(data: data)!.page(at: 0)!
        return PixelRaster(box: page.bounds(for: .cropBox), scale: scale) { page.draw(with: .cropBox, to: $0) }!
    }

    /// Mean absolute difference (0…255) of the two rasters inside `rect` (PDF points).
    static func difference(_ a: PixelRaster, _ b: PixelRaster, in rect: CGRect) -> Double {
        var total = 0.0, count = 0.0
        var y = rect.minY
        while y <= rect.maxY {
            var x = rect.minX
            while x <= rect.maxX {
                let p = a.pixel(atX: x, y: y), q = b.pixel(atX: x, y: y)
                total += Double(abs(Int(p.0) - Int(q.0)) + abs(Int(p.1) - Int(q.1)) + abs(Int(p.2) - Int(q.2))) / 3
                count += 1; x += 0.5
            }
            y += 0.5
        }
        return total / max(count, 1)
    }
}
