import AppKit
import CoreText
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
                let shift = leadingWidth(line: selected, attributed: attributed, whole: whole, body: parts.body, mark: leading, size: size, bounds: bounds, page: page)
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
    /// First choice: where PDFKit puts the first word after the mark, found by probing characters along the line. (`characterIndex(at:)` at the very edge of the line answers
    /// NSNotFound, Int.max; the old code read that as "use a guess" and the guess cut into the first letter, so it is probed inside the line.)
    /// Else (probing points along the line for the word's box)
    /// the width of the mark and space measured in the font the line is set in.
    private static func leadingWidth(line: PDFSelection, attributed: NSAttributedString, whole: String, body: Range<String.Index>,
                                     mark: String, size: CGFloat, bounds: CGRect, page: PDFPage) -> CGFloat {
        let limit = bounds.width * 0.6
        // Walk along the line until PDFKit reports the first letter of the words, and take that character's box.
        // (PDFPage.selectionForWord(at:) crashes inside PDFKit on some pages, so it is not used.)
        if let first = whole[body].first, let pageText = page.string {
            let text = pageText as NSString
            var x = bounds.minX + 0.5
            while x < bounds.minX + limit {
                let index = page.characterIndex(at: CGPoint(x: x, y: bounds.midY))
                if index != NSNotFound, index >= 0, index < text.length, index > 0,
                   text.substring(with: NSRange(location: index, length: 1)) == String(first),
                   text.substring(with: NSRange(location: index - 1, length: 1)).allSatisfy({ $0.isWhitespace || $0.unicodeScalars.allSatisfy(isMark) }) {
                    let shift = page.characterBounds(at: index).minX - bounds.minX
                    if shift > 0, shift < limit { return shift }
                    break
                }
                x += 0.5
            }
        }
        return min(measuredWidth(of: mark, in: attributed, whole: whole, body: body, size: size), limit)
    }

    /// The advance of the leading mark and the whitespace after it, set as the line sets them.
    static func measuredWidth(of mark: String, in attributed: NSAttributedString, whole: String, body: Range<String.Index>, size: CGFloat) -> CGFloat {
        let prefix = whole[whole.startIndex..<body.lowerBound]
        let range = NSRange(prefix.startIndex..<prefix.endIndex, in: whole)
        guard range.length > 0, NSMaxRange(range) <= attributed.length else { return size * 1.0 }
        let line = CTLineCreateWithAttributedString(attributed.attributedSubstring(from: range))
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        return width > 0 ? width : size * 1.0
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
