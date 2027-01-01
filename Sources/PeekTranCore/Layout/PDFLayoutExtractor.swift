import AppKit
import Foundation
import PDFKit

/// Reads the lines of a page for the layout engine: the same lines PDFKit gives the reading version
/// (`PDFTextReader`), plus each line's colour and its bullet-like marks split off.
public enum PDFLayoutExtractor {
    /// Characters that are marks, not words: bullets, arrows and geometric shapes used as list and article markers.
    static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x25A0...0x25FF, 0x2022, 0x2023, 0x2043, 0x23E9...0x23F3, 0x2605, 0x2606, 0x2794...0x27BF, 0x2B05...0x2B07: return true
        default: return false
        }
    }

    struct Split: Equatable {
        var leading: String?
        var body: Range<String.Index>
        var trailing: String?
    }

    /// Splits a line into its leading mark, its words and its trailing mark.
    static func split(_ text: String) -> Split {
        var start = text.startIndex, end = text.endIndex
        func isSpace(_ c: Character) -> Bool { c.isWhitespace }
        while start < end, isSpace(text[start]) { start = text.index(after: start) }
        while start < end, isSpace(text[text.index(before: end)]) { end = text.index(before: end) }
        var leading: String?, trailing: String?
        var probe = start
        while probe < end, text[probe].unicodeScalars.allSatisfy(isMark) { probe = text.index(after: probe) }
        if probe > start, probe < end {
            leading = String(text[start..<probe])
            start = probe
            while start < end, isSpace(text[start]) { start = text.index(after: start) }
        }
        probe = end
        while probe > start, text[text.index(before: probe)].unicodeScalars.allSatisfy(isMark) { probe = text.index(before: probe) }
        if probe < end, probe > start {
            trailing = String(text[probe..<end])
            end = probe
            while start < end, isSpace(text[text.index(before: end)]) { end = text.index(before: end) }
        }
        return Split(leading: leading, body: start..<end, trailing: trailing)
    }

    public static func lines(of page: PDFPage) -> [LayoutLine] {
        let box = page.bounds(for: .cropBox)
        guard let selection = page.selection(for: box) else { return [] }
        var result: [LayoutLine] = []
        for selected in selection.selectionsByLine() {
            let bounds = selected.bounds(for: page)
            guard !bounds.isEmpty, !bounds.isNull, !bounds.isInfinite else { continue }
            let attributed = selected.attributedString ?? NSAttributedString(string: selected.string ?? "")
            let whole = attributed.string
            let parts = split(whole)
            guard !parts.body.isEmpty else { continue }
            let body = String(whole[parts.body])
            guard body.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            let size = PDFTextReader.fontSize(of: selected) ?? bounds.height
            var line = LayoutLine(id: "L\(result.count)", text: body, bounds: bounds, size: size)
            let nsBody = NSRange(parts.body, in: whole)
            line.color = dominantColor(in: attributed, range: nsBody) ?? .nearBlack
            if let leading = parts.leading {
                line.leadingMark = leading
                let shift = leadingWidth(page: page, line: selected, whole: whole, bodyStart: parts.body.lowerBound, size: size, bounds: bounds)
                line.bounds.origin.x += shift
                line.bounds.size.width = max(1, line.bounds.width - shift)
            }
            if let trailing = parts.trailing {
                line.trailingMark = trailing
                let mark = NSRange(whole.range(of: trailing, options: .backwards)!, in: whole)
                line.trailingMarkColor = dominantColor(in: attributed, range: mark)
            }
            result.append(line)
        }
        return result
    }

    /// How far the line's words start after the left edge of its box: the width of the mark and the space after it.
    /// Read from the character boxes when the page gives them, else guessed as one font size for the mark and a third for the space.
    private static func leadingWidth(page: PDFPage, line: PDFSelection, whole: String, bodyStart: String.Index,
                                     size: CGFloat, bounds: CGRect) -> CGFloat {
        let guess = min(size * 1.33, bounds.width * 0.5)
        let first = page.characterIndex(at: CGPoint(x: bounds.minX + 0.5, y: bounds.midY))
        guard first >= 0, let pageText = page.string, first < (pageText as NSString).length else { return guess }
        let offset = whole.distance(from: whole.startIndex, to: bodyStart)
        // PDFKit's page string and the line's string agree on the characters of one line.
        let nsPage = pageText as NSString
        let target = first + offset
        guard target < nsPage.length, nsPage.substring(with: NSRange(location: target, length: 1)) == String(whole[bodyStart]) else { return guess }
        let box = page.characterBounds(at: target)
        let shift = box.minX - bounds.minX
        return shift > 0 && shift < bounds.width * 0.6 ? shift : guess
    }

    private static func dominantColor(in text: NSAttributedString, range: NSRange) -> LayoutColor? {
        guard text.length > 0, range.length > 0, NSMaxRange(range) <= text.length else { return nil }
        var votes: [String: (LayoutColor, Int)] = [:]
        text.enumerateAttribute(.foregroundColor, in: range) { value, sub, _ in
            guard let color = (value as? NSColor)?.usingColorSpace(.sRGB) else { return }
            let layout = LayoutColor(red: Double(color.redComponent), green: Double(color.greenComponent), blue: Double(color.blueComponent))
            votes[layout.key, default: (layout, 0)].1 += sub.length
        }
        return votes.values.max { $0.1 < $1.1 }?.0
    }

    /// Reads every page of `document` (1-based page numbers).
    public static func pageInputs(of document: PDFDocument, pages: [Int]) -> [(pageNumber: Int, box: CGRect, lines: [LayoutLine])] {
        pages.compactMap { number in
            guard let page = document.page(at: number - 1) else { return nil }
            return (number, page.bounds(for: .cropBox), lines(of: page))
        }
    }
}
