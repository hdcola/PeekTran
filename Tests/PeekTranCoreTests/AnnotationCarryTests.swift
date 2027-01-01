import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import PeekTranCore

/// Three pages made with Core Graphics (so the link destinations are real): a web link, a link to page 3 and a link to page 2 on page 1.
private func linkedSource() -> URL {
    let url = LayoutFixtures.tempURL("linked.pdf")
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let context = CGContext(url as CFURL, mediaBox: &box, nil)!
    for n in 1...3 {
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(box)
        func line(_ text: String, y: CGFloat, size: CGFloat) {
            let attributed = NSAttributedString(string: text, attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, size, nil)])
            context.textPosition = CGPoint(x: 60, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
        }
        line("Page \(n) headline text here", y: 700, size: 20)
        line("Page \(n) first body line of the text", y: 640, size: 12)
        line("Page \(n) second body line of the text", y: 625, size: 12)
        context.addDestination("p\(n)" as CFString, at: CGPoint(x: 0, y: 700))
        if n == 1 {
            context.setURL(URL(string: "https://example.com/x")! as CFURL, for: CGRect(x: 60, y: 638, width: 150, height: 14))
            context.setDestination("p3" as CFString, for: CGRect(x: 60, y: 623, width: 150, height: 14))
            context.setDestination("p2" as CFString, for: CGRect(x: 60, y: 698, width: 150, height: 20))
        }
        context.endPDFPage()
    }
    context.closePDF()
    return url
}

/// Three pages with a highlight and a note on page 1 and a note and a highlight on page 3 (PDFKit annotations).
private func markedSource() -> URL {
    let url = JobFixture.make(pages: 3)
    let document = PDFDocument(url: url)!
    func add(_ type: PDFAnnotationSubtype, page: Int, _ rect: CGRect, note: String? = nil) {
        let a = PDFAnnotation(bounds: rect, forType: type, withProperties: nil)
        if type == .highlight { a.markupType = .highlight }
        if let note { a.contents = note }
        document.page(at: page)!.addAnnotation(a)
    }
    add(.highlight, page: 0, CGRect(x: 60, y: 638, width: 150, height: 14))
    add(.text, page: 0, CGRect(x: 400, y: 700, width: 20, height: 20), note: "a note")
    add(.text, page: 2, CGRect(x: 400, y: 700, width: 20, height: 20), note: "page three")
    add(.highlight, page: 2, CGRect(x: 60, y: 638, width: 150, height: 14))
    document.write(to: url)
    return url
}

private func inputs(_ url: URL, translate: [Int]) -> [LayoutPageInput] {
    let document = PDFDocument(url: url)!
    return [1, 3].map { number in
        let page = document.page(at: number - 1)!
        let lines = PDFLayoutExtractor.lines(of: page)
        guard translate.contains(number) else { return LayoutPageInput(pageNumber: number, box: page.bounds(for: .cropBox), lines: lines, blocks: [], translations: [:]) }
        return LayoutPageInput(pageNumber: number, box: page.bounds(for: .cropBox), lines: lines, blocks: JobFixture.blocks(lines),
                               translations: ["b1": "这是中文标题", "b2": "这是一段中文译文，很短。"])
    }
}

struct AnnotationCarryTests {
    @Test func linksSurviveWithoutABorderAndPointIntoTheOutput() throws {
        let url = linkedSource()
        var options = LayoutRenderOptions(); options.rasterize = true
        let out = try PDFLayoutRenderer.render(source: url, pages: inputs(url, translate: [1]), options: options)
        let document = try #require(PDFDocument(data: out.data))
        #expect(document.pageCount == 2)
        let links = document.page(at: 0)!.annotations.filter { AnnotationCarrier.normalized($0.type) == "Link" }
        #expect(links.count == 2, "web link and the link to page 3; the link to page 2 points outside the output")
        #expect(links.allSatisfy { ($0.border?.lineWidth ?? 0) == 0 })
        #expect(links.contains { $0.url?.absoluteString == "https://example.com/x" })
        let internalLink = try #require(links.first { $0.url == nil })
        #expect(document.index(for: try #require(internalLink.destination?.page ?? (internalLink.action as? PDFActionGoTo)?.destination.page)) == 1)
        #expect(out.pages[0].annotationsCopied == 2 && out.pages[0].annotationsDropped == 1)   // the link to page 2 is not in the output
    }

    @Test func markupOnTranslatedWordsIsDroppedButNotesStay_andACopiedPageKeepsEverything() throws {
        let url = markedSource()
        let out = try PDFLayoutRenderer.render(source: url, pages: inputs(url, translate: [1]), options: LayoutRenderOptions())
        let document = try #require(PDFDocument(data: out.data))
        let types1 = document.page(at: 0)!.annotations.map { AnnotationCarrier.normalized($0.type) }
        #expect(types1.contains("Text") && !types1.contains("Highlight"))
        let types3 = document.page(at: 1)!.annotations.map { AnnotationCarrier.normalized($0.type) }
        #expect(types3.contains("Text") && types3.contains("Highlight"), "a page copied as it was keeps its highlight")
        #expect(out.pages[1].annotationsCopied == 2 && out.pages[1].annotationsDropped == 0)
    }

    @Test func noBorderIsPaintedAroundALinkOnTheTranslatedPage() throws {
        let url = linkedSource()
        let out = try PDFLayoutRenderer.render(source: url, pages: inputs(url, translate: [1]), options: LayoutRenderOptions())
        let page = try #require(PDFDocument(data: out.data)?.page(at: 0))
        page.displaysAnnotations = true
        let box = page.bounds(for: .cropBox)
        let raster = try #require(PixelRaster(box: box, scale: 2) { page.draw(with: .cropBox, to: $0) })
        // around the web link (60...210, 640...654) no pixel is the saturated green of the source's border colour
        let area = CGRect(x: 55, y: 636, width: 160, height: 22)
        let ring = raster.background(around: area)
        #expect(ring.color.red > 0.9 && ring.color.green > 0.9 && ring.color.blue > 0.9, "the ring around the link is paper, not a border")
    }

    @Test func canBeSwitchedOff() throws {
        let url = linkedSource()
        var options = LayoutRenderOptions(); options.keepAnnotations = false
        let out = try PDFLayoutRenderer.render(source: url, pages: inputs(url, translate: [1]), options: options)
        #expect(PDFDocument(data: out.data)!.page(at: 0)!.annotations.isEmpty)
    }
}

