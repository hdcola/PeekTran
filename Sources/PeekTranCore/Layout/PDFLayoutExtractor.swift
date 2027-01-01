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
        var columnParts = Set<Int>()
        /// Rows that may be entries of a numbered list, by their place in `result`, with the number and the words apart.
        var numbered: [Int: (number: LayoutLine, words: LayoutLine)] = [:]
        let runs = PDFFontProbe.runs(of: page)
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
                let shift = leadingWidth(attributed: attributed, whole: whole, body: parts.body, bounds: bounds)
                line.bounds.origin.x += shift
                line.bounds.size.width = max(1, line.bounds.width - shift)
            }
            if parts.trailing != nil, let end = detachedMarkStart(of: line, selection: selected, wordsEnd: NSMaxRange(nsBody), on: page) {
                // An arrow at the far end of the row (the next column's "continued" mark) that PDFKit put on this line:
                // it is not part of it. Left in, the line's box would reach across the column and over its text.
                line.bounds.size.width = end - line.bounds.minX
            } else if let trailing = parts.trailing {
                line.trailingMark = trailing
                let mark = NSRange(whole.range(of: trailing, options: .backwards)!, in: whole)
                line.trailingMarkColor = dominantColor(in: attributed, range: mark)
            }
            let traits = PDFFontProbe.traits(for: bounds, in: runs)
            line.fontSerif = traits.serif
            line.fontBold = traits.bold
            if parts.leading == nil, let (words, numbers) = splitColumns(line, selection: selected, whole: whole, body: parts.body, on: page) {
                columnParts.formUnion([result.count, result.count + 1])
                result.append(words)
                result.append(numbers)
            } else {
                if parts.leading == nil, let (number, words) = splitListNumber(line, selection: selected, whole: whole, body: parts.body, on: page) {
                    numbered[result.count] = (number, words)
                }
                result.append(line)
            }
        }
        (result, columnParts) = splittingListNumbers(result, numbered, columnParts: columnParts)
        var kept = removingRepeats(result, columnParts: columnParts)
        for index in kept.indices { kept[index].id = "L\(index)" }
        return kept
    }

    /// A row of a table comes out of PDFKit as one line: `Japan Topix 4,154.1`, name and value in two columns. Translated
    /// as one, the value moves next to the name. Where the numbers at the end stand apart from the words (more than one
    /// and a half type sizes), they are a line of their own, which has nothing to translate and stays where it is.
    private static func splitColumns(_ line: LayoutLine, selection: PDFSelection, whole: String, body: Range<String.Index>,
                                     on page: PDFPage) -> (LayoutLine, LayoutLine)? {
        let tokens = whole[body].split(whereSeparator: \.isWhitespace)
        var first = tokens.count
        while first > 0, tokens[first - 1].contains(where: \.isNumber), !tokens[first - 1].contains(where: \.isLetter) { first -= 1 }
        guard first > 0, first < tokens.count, selection.numberOfTextRanges(on: page) == 1 else { return nil }
        let start = selection.range(at: 0, on: page).location
        func part(_ range: Range<String.Index>) -> CGRect? {
            let ns = NSRange(range, in: whole)
            guard let found = page.selection(for: NSRange(location: start + ns.location, length: ns.length))?.bounds(for: page),
                  !found.isEmpty, found.midY > line.bounds.minY, found.midY < line.bounds.maxY else { return nil }
            return found
        }
        let head = body.lowerBound..<tokens[first - 1].endIndex, tail = tokens[first].startIndex..<body.upperBound
        guard let words = part(head), let numbers = part(tail), abs(words.minX - line.bounds.minX) < line.size,
              numbers.minX - words.maxX > line.size * 1.5 else { return nil }
        var left = line, right = line
        left.text = String(whole[head])
        left.bounds.size.width = words.maxX - line.bounds.minX
        left.trailingMark = nil
        right.text = String(whole[tail])
        right.isColumnValue = true
        right.bounds.origin.x = numbers.minX
        right.bounds.size.width = max(1, line.bounds.maxX - numbers.minX)
        return (left, right)
    }

    /// An entry of a table of contents: a page number and, well apart from it (more than one and a quarter type sizes),
    /// the title. The number stays where it is; only the title is translated.
    private static func splitListNumber(_ line: LayoutLine, selection: PDFSelection, whole: String, body: Range<String.Index>,
                                        on page: PDFPage) -> (LayoutLine, LayoutLine)? {
        let tokens = whole[body].split(whereSeparator: \.isWhitespace)
        guard tokens.count > 1, tokens[0].count <= 4, tokens[0].allSatisfy(\.isNumber), tokens[1].contains(where: \.isLetter),
              selection.numberOfTextRanges(on: page) == 1 else { return nil }
        let start = selection.range(at: 0, on: page).location
        func part(_ range: Range<String.Index>) -> CGRect? {
            let ns = NSRange(range, in: whole)
            guard let found = page.selection(for: NSRange(location: start + ns.location, length: ns.length))?.bounds(for: page),
                  !found.isEmpty, found.midY > line.bounds.minY, found.midY < line.bounds.maxY else { return nil }
            return found
        }
        let head = body.lowerBound..<tokens[0].endIndex, tail = tokens[1].startIndex..<body.upperBound
        guard let number = part(head), let words = part(tail), abs(number.minX - line.bounds.minX) < line.size,
              words.minX - number.maxX > line.size * 1.25 else { return nil }
        var left = line, right = line
        left.text = String(whole[head])
        left.bounds.size.width = number.maxX - line.bounds.minX
        left.trailingMark = nil
        left.isColumnValue = true
        right.text = String(whole[tail])
        right.isListEntry = true
        right.bounds.origin.x = words.minX
        right.bounds.size.width = max(1, line.bounds.maxX - words.minX)
        return (left, right)
    }

    /// The rows found by `splitListNumber` are cut only where they make a list: three numbers or more in one column.
    private static func splittingListNumbers(_ lines: [LayoutLine], _ numbered: [Int: (number: LayoutLine, words: LayoutLine)],
                                             columnParts: Set<Int>) -> ([LayoutLine], Set<Int>) {
        var result: [LayoutLine] = []
        var parts = Set<Int>()
        for (index, line) in lines.enumerated() {
            if columnParts.contains(index) { parts.insert(result.count) }
            if let split = numbered[index], numbered.values.filter({ abs($0.number.bounds.minX - split.number.bounds.minX) < 2 }).count >= 3 {
                result.append(split.number)
                result.append(split.words)
            } else {
                result.append(line)
            }
        }
        return (result, parts)
    }

    /// PDFKit can hand the words of a table row out again as shorter lines of their own. A line that lies inside a part of
    /// a split row and whose words that part already has is dropped, so that nothing is translated or set twice; so is a
    /// line that is there twice. Other long lines are left alone: PDFKit also joins the headings of several columns into
    /// one line, and there the short lines are the real ones.
    static func removingRepeats(_ lines: [LayoutLine], columnParts: Set<Int>) -> [LayoutLine] {
        var rows: [Int: [Int]] = [:]
        for (index, line) in lines.enumerated() { rows[Int(line.bounds.midY.rounded()), default: []].append(index) }
        var dropped = Set<Int>()
        for row in rows.values where row.count > 1 {
            for i in row {
                let inner = lines[i]
                let repeated = row.contains { j in
                    let outer = lines[j]
                    guard j != i, !dropped.contains(j), outer.bounds.insetBy(dx: -1, dy: -1).contains(inner.bounds) else { return false }
                    if outer.text == inner.text, inner.bounds.insetBy(dx: -1, dy: -1).contains(outer.bounds) { return true }
                    return columnParts.contains(j) && outer.text.contains(inner.text)
                }
                if repeated { dropped.insert(i) }
            }
        }
        return lines.enumerated().filter { !dropped.contains($0.offset) }.map(\.element)
    }

    /// Where the line's words end, when its trailing mark stands apart from them (more than two and a half type sizes).
    /// `wordsEnd` is the end of the words in the selection's string (UTF-16).
    private static func detachedMarkStart(of line: LayoutLine, selection: PDFSelection, wordsEnd: Int, on page: PDFPage) -> CGFloat? {
        guard selection.numberOfTextRanges(on: page) == 1 else { return nil }
        let start = selection.range(at: 0, on: page).location
        guard wordsEnd > 0, let words = page.selection(for: NSRange(location: start, length: wordsEnd))?.bounds(for: page), !words.isEmpty,
              abs(words.minX - line.bounds.minX) < line.size, line.bounds.maxX - words.maxX > line.size * 2.5 else { return nil }
        return words.maxX
    }

    /// How far the line's words start after the left edge of its box: the width of the mark and the space after it.
    ///
    /// Taken as a share of the box: the line's text is measured with CoreText in the font PDFKit reports, once up to
    /// the words and once whole, and the box width is split in that proportion. A font that differs from the real one
    /// (PDFKit says Helvetica for nearly everything) is mostly cancelled by the ratio. Not read from the page's character
    /// boxes: `characterIndex(at:)` is nil-ish at a line's edge (NSNotFound) and, where another text run lies in the same
    /// rows (a small chart note under an article line), answers with that run's letters, which put the cover 50 pt to
    /// the right and left the start of the English showing.
    static func leadingWidth(attributed: NSAttributedString, whole: String, body: Range<String.Index>, bounds: CGRect) -> CGFloat {
        let prefix = whole[whole.startIndex..<body.lowerBound]
        let prefixRange = NSRange(prefix.startIndex..<prefix.endIndex, in: whole)
        let trimmed = whole.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstIndex = whole.range(of: trimmed)?.lowerBound ?? whole.startIndex
        let wholeRange = NSRange(firstIndex..<whole.endIndex, in: whole)
        func width(_ range: NSRange) -> CGFloat {
            guard range.length > 0, NSMaxRange(range) <= attributed.length else { return 0 }
            return CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attributed.attributedSubstring(from: range)), nil, nil, nil))
        }
        // the space before the mark (if any) is not part of the box
        let leadingSpace = whole.distance(from: whole.startIndex, to: firstIndex)
        let head = NSRange(location: leadingSpace, length: max(0, prefixRange.length - leadingSpace))
        let total = width(NSRange(location: leadingSpace, length: max(0, wholeRange.length)))
        let lead = width(head)
        guard total > 0, lead > 0 else { return min(bounds.width * 0.1, 12) }
        return min(bounds.width * lead / total, bounds.width * 0.6)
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
