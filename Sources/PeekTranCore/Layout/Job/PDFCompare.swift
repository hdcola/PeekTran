import CoreGraphics
import CoreText
import Foundation
import PDFKit

/// What the right side of the side-by-side view shows for one page.
public enum CompareStatus: Equatable, Sendable {
    case waiting
    /// Being analysed, translated or written.
    case working
    case translated
    /// Rebuilt, but part of the page is still in the original language, and why (`PageReport.partialReason`).
    case partial(String)
    /// The page is shown as it was, and why (`nothingToTranslate`, `qualityCheckFailed`, …).
    case keptOriginal(String)
    case failed(String)

    public var isDone: Bool {
        switch self {
        case .translated, .partial, .keptOriginal, .failed: return true
        case .waiting, .working: return false
        }
    }

    /// One line for the bar above the pages.
    public var title: String {
        switch self {
        case .waiting: return String(localized: "Waiting")
        case .working: return String(localized: "Working")
        case .translated: return String(localized: "Translated")
        case .partial(let why): return String(localized: "Partly translated: \(Self.partialReasonText(why))")
        case .keptOriginal(let reason): return String(localized: "Left as it was: \(Self.reasonText(reason))")
        case .failed(let message): return String(localized: "Failed: \(message)")
        }
    }

    public static func partialReasonText(_ why: String) -> String {
        switch why {
        case "missingTranslation": return String(localized: "some text got no translation")
        case "busyBackground": return String(localized: "some text is on a picture or a patterned background")
        case "belowMinimumSize": return String(localized: "some translations do not fit at a readable size")
        case "failedSelfCheck": return String(localized: "some translations would have overlapped other text")
        case "unassigned": return String(localized: "the page analysis left some lines out")
        default: return String(localized: "some text could not be set")
        }
    }

    public static func reasonText(_ reason: String) -> String {
        switch reason {
        case "nothingToTranslate": return String(localized: "nothing to translate")
        case "qualityCheckFailed": return String(localized: "the result did not pass the page check")
        case "rotatedPage": return String(localized: "rotated page")
        case "notRequested": return String(localized: "not requested")
        default: return reason
        }
    }
}

/// The two documents of the side-by-side view, page for page the same size: the original's chosen pages on the left, and on the
/// right a page for each of them that is the translation when it is ready and otherwise says why it is not. With equal pages,
/// the same scale and the same scroll offset line the two up.
///
/// Nothing here shares a PDF page with anything else. The left side is its own copy of the source (pages not chosen removed), and
/// the right side is written anew, as one PDF in memory, each time a page changes: its pages are drawn (not copied) from the
/// translated page's data, the placeholder, or the original. Pages copied between documents (`PDFPage.copy()`) keep using the
/// PDF structure of the document they came from, which crashed PDFKit's accessibility (recursive lock on a tagged PDF) and
/// drew blank once that document was gone.
public final class PDFCompareDocuments {
    public let pages: [Int]
    public let left: PDFDocument
    /// Replaced by a new document whenever a page changed (`generation` goes up); hold on to the document, not the pages.
    public private(set) var right: PDFDocument
    /// Goes up each time `right` is a new document.
    public private(set) var generation = 0
    private let sizes: [CGSize]
    private let source: URL
    private var applied: [Int: String] = [:]
    private var latest: [Int: (CompareStatus, Data?)] = [:]
    /// Two finished files side by side: the right side is the file itself and never written anew.
    private var isFixed = false

    /// Source page numbers (1-based) in the order shown.
    public init?(source: URL, pages: [Int]) {
        guard let left = PDFDocument(url: source), !pages.isEmpty, pages.allSatisfy({ $0 >= 1 && $0 <= left.pageCount }) else { return nil }
        var sizes: [CGSize] = []
        for number in pages { sizes.append(left.page(at: number - 1)!.bounds(for: .cropBox).size) }
        // keep only the chosen pages, in the order given
        let keep = Set(pages.map { $0 - 1 })
        for index in stride(from: left.pageCount - 1, through: 0, by: -1) where !keep.contains(index) { left.removePage(at: index) }
        guard left.pageCount == pages.count else { return nil }
        self.pages = pages; self.left = left; self.sizes = sizes; self.source = source
        guard let right = Self.compose(source: source, pages: pages, sizes: sizes, statuses: [:], translated: [:]) else { return nil }
        self.right = right
        for number in pages { applied[number] = Self.signature(.waiting, data: nil) }
    }

    /// Two files that are both finished (an original and an exported translation): `pages[i]` is the original's page
    /// (1-based, ascending) that the translation's page i shows. The original loses the other pages in memory only;
    /// the translation is shown as it is. Nothing is written to disk.
    public init?(original: URL, translation: URL, pages: [Int]) {
        guard let left = PDFDocument(url: original), let right = PDFDocument(url: translation), !left.isLocked, !right.isLocked,
              !pages.isEmpty, pages.count == right.pageCount, zip(pages, pages.dropFirst()).allSatisfy({ $0 < $1 }),
              pages.first! >= 1, pages.last! <= left.pageCount else { return nil }
        let keep = Set(pages.map { $0 - 1 })
        for index in stride(from: left.pageCount - 1, through: 0, by: -1) where !keep.contains(index) { left.removePage(at: index) }
        guard left.pageCount == pages.count else { return nil }
        self.pages = pages; self.left = left; self.right = right; self.sizes = []; self.source = original
        isFixed = true
    }

    /// Brings the right side up to date; when any page changed, `right` is a new document. Returns the indices that changed.
    @discardableResult
    public func update(statuses: [Int: CompareStatus], translated: [Int: Data]) -> [Int] {
        guard !isFixed else { return [] }
        var changed: [Int] = []
        var signatures: [Int: String] = [:]
        for (index, number) in pages.enumerated() {
            let status = statuses[number] ?? .waiting
            let signature = Self.signature(status, data: translated[number])
            signatures[number] = signature
            if applied[number] != signature { changed.append(index) }
        }
        guard !changed.isEmpty, let document = Self.compose(source: source, pages: pages, sizes: sizes, statuses: statuses, translated: translated) else { return [] }
        right = document
        generation += 1
        applied = signatures
        return changed
    }

    /// The same place on the other side: the destination (page and point) as one on the page with the same index.
    public func destination(on side: Side, matching other: PDFDestination) -> PDFDestination? {
        let from = side == .right ? left : right, to = side == .right ? right : left
        guard let page = other.page else { return nil }
        let index = from.index(for: page)
        guard index != NSNotFound, let target = to.page(at: index) else { return nil }
        // The same distance from the corner of the visible page: the two pages need not share an origin.
        let here = page.bounds(for: .cropBox).origin, there = target.bounds(for: .cropBox).origin
        return PDFDestination(page: target, at: CGPoint(x: other.point.x - here.x + there.x, y: other.point.y - here.y + there.y))
    }

    public enum Side { case left, right }

    /// Index of a page of either side (nil for a page of another document).
    public func index(of page: PDFPage) -> Int? {
        for document in [left, right] { let i = document.index(for: page); if i != NSNotFound { return i } }
        return nil
    }

    static func signature(_ status: CompareStatus, data: Data?) -> String {
        "\(status)|\(data.map { $0.count } ?? -1)"
    }

    // MARK: - Writing the right side

    private static func compose(source: URL, pages: [Int], sizes: [CGSize], statuses: [Int: CompareStatus], translated: [Int: Data]) -> PDFDocument? {
        let output = NSMutableData()
        guard let consumer = CGDataConsumer(data: output as CFMutableData) else { return nil }
        var first = CGRect(origin: .zero, size: sizes[0])
        guard let context = CGContext(consumer: consumer, mediaBox: &first, nil) else { return nil }
        let original = CGPDFDocument(source as CFURL)
        for (index, number) in pages.enumerated() {
            var box = CGRect(origin: .zero, size: sizes[index])
            context.beginPDFPage([kCGPDFContextMediaBox as String: Data(bytes: &box, count: MemoryLayout<CGRect>.size)] as CFDictionary)
            let status = statuses[number] ?? .waiting
            var isPartial = false
            if case .partial = status { isPartial = true }
            if status == .translated || isPartial, let data = translated[number], let provider = CGDataProvider(data: data as CFData),
               let piece = CGPDFDocument(provider), let page = piece.page(at: 1) {
                let crop = page.getBoxRect(.cropBox)
                context.saveGState()
                context.translateBy(x: -crop.minX, y: -crop.minY)
                context.drawPDFPage(page)
                context.restoreGState()
                if isPartial {
                    context.setFillColor(CGColor(red: 1, green: 0.62, blue: 0.2, alpha: 0.92))
                    let band = CGRect(x: 0, y: sizes[index].height - 34, width: sizes[index].width, height: 34)
                    context.fill(band)
                    drawCentered(status.title, in: band, size: 13, color: CGColor(gray: 0.1, alpha: 1), context: context)
                }
            } else {
                draw(status == .translated || isPartial ? .working : status, size: sizes[index], original: original?.page(at: number), in: context)
            }
            context.endPDFPage()
        }
        context.closePDF()
        return PDFDocument(data: output as Data)
    }

    /// A page of the same size: grey with the status in the middle; for a page left as it was, the original with a band on top.
    private static func draw(_ status: CompareStatus, size: CGSize, original: CGPDFPage?, in context: CGContext) {
        let box = CGRect(origin: .zero, size: size)
        if case .keptOriginal = status, let original {
            let crop = original.getBoxRect(.cropBox)
            context.saveGState()
            context.translateBy(x: -crop.minX, y: -crop.minY)
            context.drawPDFPage(original)
            context.restoreGState()
            context.setFillColor(CGColor(red: 1, green: 0.85, blue: 0.3, alpha: 0.92))
            let band = CGRect(x: 0, y: size.height - 34, width: size.width, height: 34)
            context.fill(band)
            drawCentered(status.title, in: band, size: 13, color: CGColor(gray: 0.1, alpha: 1), context: context)
        } else {
            context.setFillColor(CGColor(gray: status == .working ? 0.92 : 0.95, alpha: 1))
            context.fill(box)
            let tint: CGColor
            switch status {
            case .failed: tint = CGColor(red: 0.8, green: 0.15, blue: 0.1, alpha: 1)
            case .working: tint = CGColor(red: 0.1, green: 0.4, blue: 0.85, alpha: 1)
            default: tint = CGColor(gray: 0.45, alpha: 1)
            }
            let area = CGRect(x: 24, y: size.height / 2 - 60, width: size.width - 48, height: 120)
            drawCentered(status.title, in: area, size: 22, color: tint, context: context)
        }
    }

    private static func drawCentered(_ text: String, in rect: CGRect, size: CGFloat, color: CGColor, context: CGContext) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let attributed = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("PingFangSC-Regular" as CFString, size, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph,
        ])
        let setter = CTFramesetterCreateWithAttributedString(attributed)
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: 0, length: 0), nil, CGSize(width: rect.width, height: .greatestFiniteMagnitude), nil)
        let target = CGRect(x: rect.minX, y: rect.midY - fit.height / 2, width: rect.width, height: fit.height)
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: target, transform: nil), nil)
        CTFrameDraw(frame, context)
    }
}
