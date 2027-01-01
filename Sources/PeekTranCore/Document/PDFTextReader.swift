import CoreGraphics
import Foundation
import PDFKit

/// A PDF read for translation: its text layer, put back into paragraphs, for a *reading version*
/// (Markdown with a marker per page). The layout is not rebuilt.
///
/// A PDF has no paragraphs, only text placed by position. `PDFTextReader` takes the lines PDFKit
/// reports (with their boxes) and `PDFParagraphBuilder` decides where a paragraph starts from
/// the gap between lines, the size of the text, indentation, list markers and short last lines. It also
/// drops running headers, footers and page numbers (the same line in the top or bottom margin
/// of several pages), joins words hyphenated at a line end, and marks large text as a heading.
/// Multi-column pages are read in the order PDFKit reports; formulas, tables, footnotes and figure
/// captions come out as the lines they are. A paragraph does not continue across a page break.
///
/// A PDF is untrusted input: it is opened by PDFKit (no scripts run; nothing is rendered), the file
/// is capped at 100 MB and 2000 pages, and a locked, restricted, picture-only or damaged file is
/// refused with its own message.
public enum PDFTextReader {
    public static let maximumBytes = 100 * 1024 * 1024
    public static let maximumPages = 2000

    public struct Result: Sendable {
        public let segments: [DocumentSegment]
        public let pageCount: Int
    }

    public static func read(_ url: URL) throws -> Result {
        try Task.checkCancellation()
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size > maximumBytes { throw DocumentError.tooLarge(maximumBytes / 1024 / 1024) }
        // PDF readers accept the header anywhere in the first kilobyte.
        guard let head = try? FileHandle(forReadingFrom: url).read(upToCount: 1024),
              head.range(of: Data("%PDF-".utf8)) != nil else { throw DocumentError.notAPDFFile }
        guard let document = PDFDocument(url: url) else { throw DocumentError.notAPDFFile }
        if document.isLocked { throw DocumentError.encryptedPDF }
        guard document.pageCount > 0 else { throw DocumentError.notAPDFFile }
        if document.pageCount > maximumPages { throw DocumentError.tooManyPages(maximumPages) }
        if document.isEncrypted, !document.allowsCopying { throw DocumentError.copyRestrictedPDF }

        var pages: [PDFParagraphBuilder.Page] = []
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            guard let page = document.page(at: index) else { continue }
            pages.append(PDFParagraphBuilder.Page(number: index + 1, box: page.bounds(for: .cropBox), lines: lines(of: page)))
        }
        let segments = PDFParagraphBuilder.segments(pages: pages)
        guard segments.contains(where: { $0.isTranslatable }) else { throw DocumentError.scannedPDF }
        return Result(segments: segments, pageCount: document.pageCount)
    }

    /// The size of the font most of the line is set in. The box of a line is no guide to it: superscripts
    /// (author marks) make it taller, and a sideways line has its length as height.
    private static func fontSize(of line: PDFSelection) -> CGFloat? {
        guard let attributed = line.attributedString, attributed.length > 0 else { return nil }
        var weights: [CGFloat: Int] = [:]
        attributed.enumerateAttribute(.font, in: NSRange(location: 0, length: attributed.length)) { value, range, _ in
            guard let font = value as? NSFont else { return }
            weights[(font.pointSize * 2).rounded() / 2, default: 0] += range.length
        }
        return weights.max { $0.value < $1.value }?.key
    }

    private static func lines(of page: PDFPage) -> [PDFParagraphBuilder.Line] {
        let box = page.bounds(for: .cropBox)
        guard let selection = page.selection(for: box) else { return [] }
        return selection.selectionsByLine().compactMap { line in
            guard let text = line.string else { return nil }
            let bounds = line.bounds(for: page)
            guard !bounds.isEmpty, !bounds.isNull, !bounds.isInfinite else { return nil }
            return PDFParagraphBuilder.Line(text: text, bounds: bounds, size: fontSize(of: line) ?? bounds.height)
        }
    }
}

/// The geometry rules, on plain values so they can be tested without a PDF.
enum PDFParagraphBuilder {
    struct Line: Equatable {
        var text: String
        var bounds: CGRect
        /// The font size of the text (its box height when the font is not known).
        var size: CGFloat
        var midY: CGFloat { bounds.midY }

        init(text: String, bounds: CGRect, size: CGFloat? = nil) {
            self.text = text
            self.bounds = bounds
            self.size = size ?? bounds.height
        }

        /// Text set sideways (the arXiv stamp down the margin): its box is taller than it is wide.
        var isSideways: Bool { text.count >= 4 && bounds.height > 2 * bounds.width }
    }

    struct Page {
        var number: Int
        var box: CGRect
        var lines: [Line]
    }

    struct Paragraph: Equatable {
        var prefix: String
        var body: String
    }

    // MARK: - Whole document

    static func segments(pages: [Page]) -> [DocumentSegment] {
        let cleaned = removingRunningText(pages.map { page in
            var page = page
            page.lines = page.lines.filter { !$0.isSideways }
            return page
        })
        let bodyHeight = typicalHeight(of: cleaned.flatMap(\.lines))
        var entries: [(page: Int, paragraph: Paragraph)] = []
        for page in cleaned {
            for paragraph in self.paragraphs(in: page.lines, bodyHeight: bodyHeight) {
                // A paragraph that goes on in the next column or on the next page: no full stop
                // before the break, and the text after it starts in lower case.
                if let last = entries.last, continues(last.paragraph, with: paragraph) {
                    entries[entries.count - 1].paragraph.body = appending(paragraph.body, to: last.paragraph.body)
                } else {
                    entries.append((page.number, paragraph))
                }
            }
        }
        var segments: [DocumentSegment] = []
        var markedPage = 0
        for (page, paragraph) in demotingRepeatedHeadings(entries) {
            if page != markedPage {
                segments.append(.verbatim(pageMarker(page)))
                markedPage = page
            }
            if DocumentSegment.hasTranslatableText(paragraph.body) {
                segments.append(.text(paragraph.body, prefix: paragraph.prefix, pairable: true, escapesMarkdown: true))
            } else {
                segments.append(.verbatim(paragraph.prefix + MarkdownEscaping.escape(paragraph.body)))
            }
            segments.append(.verbatim("\n\n"))
        }
        return segments
    }

    static func continues(_ first: Paragraph, with next: Paragraph) -> Bool {
        guard !first.prefix.hasPrefix("#"), next.prefix.isEmpty, !endsSentence(first.body),
              let start = next.body.first, start.isLowercase else { return false }
        return true
    }

    /// Where a page starts in the reading version. The number is the page's position in the file,
    /// and is the same in every language, so it is not translated.
    static func pageMarker(_ number: Int) -> String {
        "<a id=\"page-\(number)\"></a>\n\n**— \(number) —**\n\n"
    }

    // MARK: - Headers, footers, page numbers

    /// A line in the top or bottom margin that is a page number, or that comes back (digits aside)
    /// on at least half of the pages and on two or more.
    static func removingRunningText(_ pages: [Page]) -> [Page] {
        var counts: [String: Int] = [:]
        for page in pages {
            var seen = Set<String>()
            for line in page.lines where inMargin(line, of: page) {
                let key = signature(line.text)
                if !key.isEmpty, seen.insert(key).inserted { counts[key, default: 0] += 1 }
            }
        }
        let needed = max(2, (pages.count + 1) / 2)
        return pages.map { page in
            var page = page
            page.lines = page.lines.filter { line in
                guard inMargin(line, of: page) else { return true }
                if isPageNumber(line.text) { return false }
                return (counts[signature(line.text)] ?? 0) < needed
            }
            return page
        }
    }

    private static func inMargin(_ line: Line, of page: Page) -> Bool {
        let fraction = (line.midY - page.box.minY) / max(page.box.height, 1)
        return fraction > 0.91 || fraction < 0.09
    }

    static func signature(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return String(trimmed.map { $0.isNumber ? "#" : $0 }).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// "3", "- 3 -", "Page 3", "3 / 10", "iv".
    static func isPageNumber(_ text: String) -> Bool {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.wholeMatch(of: #/(?i)(?:page|p\.|seite|página|页)?\s*[-–—]?\s*(?:\d{1,5}|[ivxlc]{1,6})\s*[-–—]?(?:\s*(?:/|of)\s*\d{1,5})?/#) != nil
    }

    /// The height of most of the text: the body size, found as the most common rounded line height,
    /// weighted by the number of characters.
    static func typicalHeight(of lines: [Line]) -> CGFloat {
        var weights: [Int: Int] = [:]
        for line in lines { weights[Int(line.size.rounded()), default: 0] += line.text.count }
        return CGFloat(weights.max { $0.value < $1.value }?.key ?? 12)
    }

    // MARK: - Paragraphs

    static func paragraphs(in lines: [Line], bodyHeight: CGFloat) -> [Paragraph] {
        let lines = mergingFragments(lines.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        guard !lines.isEmpty else { return [] }
        let pitch = typicalPitch(lines)
        var groups: [[Line]] = []
        var current: [Line] = []
        for line in lines {
            if let previous = current.last, startsNewParagraph(previous, line, pitch: pitch, all: lines) {
                groups.append(current)
                current = []
            }
            current.append(line)
        }
        groups.append(current)
        return groups.compactMap { paragraph(from: $0, bodyHeight: bodyHeight) }
    }

    /// PDFKit reports a line in several pieces when the font changes along it (Chinese text set in
    /// two fonts comes out as `机器翻译是利` and `用计算机…` on one baseline). Neighbouring pieces on
    /// one baseline with less than a line's height between them are one line; a wider gap is another column.
    static func mergingFragments(_ lines: [Line]) -> [Line] {
        var merged: [Line] = []
        for line in lines {
            if var last = merged.last {
                let height = max(last.bounds.height, line.bounds.height)
                let gap = line.bounds.minX - last.bounds.maxX
                if abs(last.midY - line.midY) < 0.3 * height, (abs(last.bounds.height - line.bounds.height) < 0.3 * height || isBulletGlyph(last.text)),
                   gap > -0.2 * height, gap < height || (isBulletGlyph(last.text) && gap < 4 * height) {
                    let bulletFirst = isBulletGlyph(last.text)
                    let tight = gap < 0.12 * height || isCJKOrFullWidth(last.text.last) || isCJKOrFullWidth(line.text.first)
                    last.text += (tight ? "" : " ") + line.text
                    last.bounds = last.bounds.union(line.bounds)
                    last.size = bulletFirst ? line.size : max(last.size, line.size)
                    merged[merged.count - 1] = last
                    continue
                }
            }
            merged.append(line)
        }
        return merged
    }

    /// A bullet drawn as a text glyph of its own, set apart from the item's text.
    static func isBulletGlyph(_ text: String) -> Bool {
        let value = text.trimmingCharacters(in: .whitespaces)
        return value.count == 1 && "•·▪◦●■□○‣–—-*".contains(value)
    }

    /// The usual distance between the middles of two following lines of one paragraph on the page.
    static func typicalPitch(_ lines: [Line]) -> CGFloat {
        var distances: [CGFloat] = []
        for (a, b) in zip(lines, lines.dropFirst()) {
            let dy = a.midY - b.midY
            let height = max(a.bounds.height, b.bounds.height)
            if dy > 0.5 * height, dy < 2.2 * height, abs(a.bounds.height - b.bounds.height) < 0.2 * height { distances.append(dy) }
        }
        guard !distances.isEmpty else { return 0 }
        return distances.sorted()[distances.count / 2]
    }

    static func startsNewParagraph(_ a: Line, _ b: Line, pitch: CGFloat, all: [Line]) -> Bool {
        let height = max(a.bounds.height, b.bounds.height)
        let dy = a.midY - b.midY
        // The next line is not below: another column, or a caption.
        if dy <= 0.5 * height { return true }
        // Another size of text: a heading, a caption.
        if abs(a.size - b.size) > 0.2 * max(a.size, b.size) { return true }
        if pitch > 0, dy > 1.45 * pitch { return true }
        // No line pairs to measure the spacing on this page: a gap of more than a line and a third.
        if pitch == 0, dy > 1.3 * min(a.bounds.height, b.bounds.height) { return true }
        if startsWithListMarker(b.text) { return true }
        let aIsItem = startsWithListMarker(a.text)
        // First-line indent. (A list item's later lines hang under its text, so they are not new.)
        if !aIsItem, b.bounds.minX - a.bounds.minX > 0.9 * height, overlapsHorizontally(a, b) { return true }
        // A short last line that ends a sentence.
        if endsSentence(a.text) {
            let column = all.filter { $0.bounds.maxX > a.bounds.minX && $0.bounds.minX < a.bounds.maxX }
            let right = column.map(\.bounds.maxX).max() ?? a.bounds.maxX
            let left = column.map(\.bounds.minX).min() ?? a.bounds.minX
            if right - a.bounds.maxX > 0.15 * max(right - left, 1) { return true }
        }
        return false
    }

    private static func overlapsHorizontally(_ a: Line, _ b: Line) -> Bool {
        b.bounds.minX < a.bounds.maxX && b.bounds.maxX > a.bounds.minX
    }

    static let sentenceEnds: Set<Character> = [".", "!", "?", "。", "！", "？", "…", ":", "：", "”", "\"", "’", ")", "）", ";", "；"]

    static func endsSentence(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last else { return false }
        return sentenceEnds.contains(last)
    }

    // MARK: List markers

    private static let bulletMarker = #/^[•·▪◦●■□○‣\-–—*]\s+\S/#
    private static let numberMarker = #/^(?:\d{1,3}[.)]|\([a-zA-Z0-9]{1,3}\)|[a-z]\))\s+\S/#

    static func startsWithListMarker(_ text: String) -> Bool {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.prefixMatch(of: bulletMarker) != nil || value.prefixMatch(of: numberMarker) != nil
    }

    /// Whether large text can be a heading by its words. A licence notice or a caption set in a big font is
    /// a sentence: long, or ending in a full stop or comma. A heading is a short phrase.
    static func looksLikeHeadingText(_ text: String) -> Bool {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let last = value.last, ".,;:，。；、".contains(last) { return false }
        let cjk = value.filter { isCJKOrFullWidth($0) }.count
        if cjk * 2 > value.count { return value.count <= 60 }
        return value.split(whereSeparator: \.isWhitespace).count <= 16
    }

    /// Text that comes back as a "heading" again and again (the labels inside a figure: "Input-Input Layer5"
    /// once per attention head) is not one: a heading that comes back on the same page
    /// is set as plain text (the same title on several pages is normal).
    static func demotingRepeatedHeadings(_ entries: [(page: Int, paragraph: Paragraph)]) -> [(page: Int, paragraph: Paragraph)] {
        var perPage: [String: Int] = [:]
        for entry in entries where entry.paragraph.prefix.hasPrefix("#") {
            let key = signature(entry.paragraph.body)
            perPage["\(entry.page)|\(key)", default: 0] += 1
        }
        return entries.map { entry in
            var entry = entry
            let key = signature(entry.paragraph.body)
            if entry.paragraph.prefix.hasPrefix("#"), perPage["\(entry.page)|\(key)"]! >= 2 {
                entry.paragraph.prefix = ""
            }
            return entry
        }
    }

    private static func paragraph(from lines: [Line], bodyHeight: CGFloat) -> Paragraph? {
        var body = join(lines.map { $0.text })
        guard !body.isEmpty else { return nil }
        let height = lines.map(\.size).reduce(0, +) / CGFloat(lines.count)
        // Large text of a few lines: a heading.
        if lines.count <= 3, bodyHeight > 0, height >= bodyHeight * 1.2, looksLikeHeadingText(body) {
            return Paragraph(prefix: height >= bodyHeight * 1.6 ? "# " : "## ", body: body)
        }
        var prefix = ""
        if let bullet = body.prefixMatch(of: #/^[•·▪◦●■□○‣\-–—*]\s+(?=\S)/#) {
            prefix = "- "
            body = String(body[bullet.range.upperBound...])
        } else if let number = body.prefixMatch(of: #/^(?:\d{1,3}[.)]|\([a-zA-Z0-9]{1,3}\)|[a-z]\))\s+(?=\S)/#) {
            prefix = String(number.output.trimmingCharacters(in: .whitespaces)) + " "
            body = String(body[number.range.upperBound...])
        }
        return body.isEmpty ? nil : Paragraph(prefix: prefix, body: body)
    }

    // MARK: Joining lines

    /// One line of text from a paragraph's lines: a word hyphenated at the line end is put back
    /// together (a hyphen inside the word's first half stays: "state-of-the-\nart"), text in
    /// Chinese or Japanese is joined without a space.
    static func join(_ rawLines: [String]) -> String {
        var result = ""
        for raw in rawLines { result = appending(clean(raw), to: result) }
        return result
    }

    /// `line` (already clean) after `text`: the rules of `join` for one join.
    static func appending(_ line: String, to text: String) -> String {
        guard let last = text.last, let first = line.first else { return text.isEmpty ? line : text }
        var result = text
        if last == "\u{AD}" {
            result.removeLast()
            result += line
        } else if last == "-", first.isLowercase, text.dropLast().last?.isLetter == true {
            // "English-" + "to-German", "state-of-the-" + "art": a compound keeps its hyphen.
            let word = text.dropLast().suffix(40).split(whereSeparator: { $0 == " " }).last ?? ""
            let continuation = line.prefix { $0 != " " }
            if word.contains("-") || continuation.contains("-") { result += line } else { result.removeLast(); result += line }
        } else if isCJKOrFullWidth(last) || isCJKOrFullWidth(first) {
            result += line
        } else {
            result += " " + line
        }
        return result
    }

    static func clean(_ text: String) -> String {
        let scalars = text.unicodeScalars.map { scalar -> Character in
            if scalar == "\u{00A0}" || scalar == "\t" || scalar == "\u{2028}" { return " " }
            if scalar.properties.generalCategory == .control || scalar == "\u{FFFC}" || scalar == "\u{FFFD}" { return " " }
            return Character(scalar)
        }
        return String(scalars).split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\r" }).joined(separator: " ")
    }

    private static func isCJKOrFullWidth(_ character: Character?) -> Bool {
        character?.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x2E80...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0x3000...0x303F, 0x20000...0x2FFFF, 0xAC00...0xD7AF: return true
            default: return false
            }
        } ?? false
    }
}
