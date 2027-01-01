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
    /// The page is shown as it was, and why (`nothingToTranslate`, `qualityCheckFailed`, …).
    case keptOriginal(String)
    case failed(String)

    public var isDone: Bool {
        switch self {
        case .translated, .keptOriginal, .failed: return true
        case .waiting, .working: return false
        }
    }

    /// One line for the bar above the pages.
    public var title: String {
        switch self {
        case .waiting: return String(localized: "Waiting")
        case .working: return String(localized: "Working")
        case .translated: return String(localized: "Translated")
        case .keptOriginal(let reason): return String(localized: "Left as it was: \(Self.reasonText(reason))")
        case .failed(let message): return String(localized: "Failed: \(message)")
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
public final class PDFCompareDocuments {
    public let pages: [Int]
    public let left: PDFDocument
    public let right: PDFDocument
    private let sizes: [CGRect]
    private let sourcePages: [PDFPage]
    private var applied: [Int: String] = [:]

    /// Source page numbers (1-based) in the order shown.
    public init?(source: URL, pages: [Int]) {
        guard let document = PDFDocument(url: source), !pages.isEmpty else { return nil }
        let left = PDFDocument(), right = PDFDocument()
        var boxes: [CGRect] = [], copies: [PDFPage] = []
        for number in pages {
            guard let page = document.page(at: number - 1), let copy = page.copy() as? PDFPage,
                  let placeholderSource = page.copy() as? PDFPage else { return nil }
            left.insert(copy, at: left.pageCount)
            boxes.append(page.bounds(for: .cropBox))
            copies.append(placeholderSource)
        }
        self.pages = pages; self.left = left; self.right = right; self.sizes = boxes; self.sourcePages = copies
        for (index, box) in boxes.enumerated() {
            guard let page = Self.placeholder(.waiting, size: box.size, original: nil) else { return nil }
            right.insert(page, at: index)
            applied[pages[index]] = Self.signature(.waiting, data: nil)
        }
    }

    /// Brings the right side up to date. Only pages whose status (or picture) changed are replaced, so a view keeps its place.
    /// Returns the indices that changed.
    @discardableResult
    public func update(statuses: [Int: CompareStatus], translated: [Int: Data]) -> [Int] {
        var changed: [Int] = []
        for (index, number) in pages.enumerated() {
            let status = statuses[number] ?? .waiting
            let data = translated[number]
            let signature = Self.signature(status, data: data)
            guard applied[number] != signature else { continue }
            guard let page = rightPage(index: index, status: status, data: data) else { continue }
            right.removePage(at: index)
            right.insert(page, at: index)
            applied[number] = signature
            changed.append(index)
        }
        return changed
    }

    /// The same place on the other side: the left document's destination (page and point) as a destination on the right's page with
    /// the same index, and the other way round. Both sides have equal pages, so the point is the same.
    public func destination(on side: Side, matching other: PDFDestination) -> PDFDestination? {
        let from = side == .right ? left : right, to = side == .right ? right : left
        guard let page = other.page, let index = Optional(from.index(for: page)), index != NSNotFound, let target = to.page(at: index) else { return nil }
        return PDFDestination(page: target, at: other.point)
    }

    public enum Side { case left, right }

    /// Index of a page of either side (nil for a page of another document).
    public func index(of page: PDFPage) -> Int? {
        for document in [left, right] { let i = document.index(for: page); if i != NSNotFound { return i } }
        return nil
    }

    private func rightPage(index: Int, status: CompareStatus, data: Data?) -> PDFPage? {
        if status == .translated, let data, let page = PDFDocument(data: data)?.page(at: 0), let copy = page.copy() as? PDFPage { return copy }
        let original = sourcePages[index].copy() as? PDFPage
        return Self.placeholder(status == .translated ? .working : status, size: sizes[index].size, original: original)
    }

    static func signature(_ status: CompareStatus, data: Data?) -> String {
        "\(status)|\(data.map { $0.count } ?? -1)"
    }

    /// A page of the same size: grey with the status in the middle; for a page left as it was, the original with a band on top.
    static func placeholder(_ status: CompareStatus, size: CGSize, original: PDFPage?) -> PDFPage? {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else { return nil }
        var box = CGRect(origin: .zero, size: size)
        guard let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        context.beginPDFPage(nil)
        if case .keptOriginal = status, let original, let cg = original.pageRef {
            let crop = original.bounds(for: .cropBox)
            context.saveGState()
            context.translateBy(x: -crop.minX, y: -crop.minY)
            context.drawPDFPage(cg)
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
        context.endPDFPage()
        context.closePDF()
        return PDFDocument(data: data as Data)?.page(at: 0)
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
