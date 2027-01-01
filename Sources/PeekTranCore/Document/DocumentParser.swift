import Foundation

/// Reads a document into segments. Pure and synchronous.
public enum DocumentParser {
    public static func parse(_ text: String, format: DocumentFormat) -> [DocumentSegment] {
        // CRLF is normalised here and restored by the caller (`DocumentText`).
        switch format {
        case .plainText: return parsePlainText(text)
        case .markdown: return parseMarkdown(text)
        case .docx: return []  // Word files are read by `DocxPackage`
        case .epub: return []  // EPUB files are read by `EpubPackage`
        case .pdf: return []  // PDFs are read by `PDFTextReader`
        }
    }

    // MARK: - Plain text

    /// One segment per line, after `SelectionTextChunker`'s rule for
    /// hard-wrapped text (a full-width line continues on the next one).
    static func parsePlainText(_ text: String) -> [DocumentSegment] {
        var segments: [DocumentSegment] = []
        let lines = SelectionTextChunker.logicalLines(of: text)
        for (index, line) in lines.enumerated() {
            if index > 0 { segments.append(.verbatim("\n")) }
            appendLine(line, prefixPattern: listPrefix, to: &segments)
        }
        return segments
    }

    /// Leading whitespace and a list marker ("  - ", "3. ", "• ").
    private static let listPrefix = #/^\s*(?:[-*+•·▪◦‣]\s+|\d{1,3}(?:[.)]\s+|、\s*))?/#

    private static func appendLine(_ line: String, prefixPattern: Regex<Substring>, to segments: inout [DocumentSegment]) {
        var prefix = ""
        var rest = Substring(line)
        if let match = line.prefixMatch(of: prefixPattern) {
            prefix = String(match.output)
            rest = line[match.range.upperBound...]
        }
        let body = String(rest).trimmingCharacters(in: .whitespaces)
        guard DocumentSegment.hasTranslatableText(body) else {
            segments.append(.verbatim(line))
            return
        }
        segments.append(.text(body, prefix: prefix))
    }

    // MARK: - Markdown

    private static let fenceOpen = #/^ {0,3}(`{3,}|~{3,})/#
    private static let horizontalRule = #/^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$/#
    private static let setextUnderline = #/^ {0,3}(?:=+|-+)[ \t]*$/#
    private static let htmlBlock = #/^ {0,3}<\/?[A-Za-z!?]/#
    private static let linkDefinition = #/^ {0,3}\[(?!\^)[^\]]+\]:[ \t]*\S/#
    private static let heading = #/^( {0,3}#{1,6}[ \t]+)(.*?)([ \t]+#+[ \t]*)?$/#
    private static let tableSeparator = #/^[ \t]*\|?[ \t]*:?-+:?[ \t]*(?:\|[ \t]*:?-+:?[ \t]*)*\|?[ \t]*$/#
    /// Quote markers, then a list marker (with a task box) or a footnote label.
    private static let blockPrefix =
        #/^((?:[ \t]*>)*[ \t]*(?:(?:[-*+]|\d{1,9}[.)])[ \t]+(?:\[[ xX]\][ \t]+)?|\[\^[^\]]+\]:[ \t]+)?)/#
    private static let listMarker = #/[-*+]|\d{1,9}[.)]|\[\^[^\]]+\]:/#

    static func parseMarkdown(_ text: String) -> [DocumentSegment] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var segments: [DocumentSegment] = []
        var firstLineEmitted = false
        /// Ends the current output line; every line but the first is preceded by one.
        func newLine() {
            if firstLineEmitted { segments.append(.verbatim("\n")) }
            firstLineEmitted = true
        }

        var paragraph: (prefix: String, quoteDepth: Int, body: String)?
        func flushParagraph() {
            guard let current = paragraph else { return }
            paragraph = nil
            newLine()
            if DocumentSegment.hasTranslatableText(current.body) {
                segments.append(.text(current.body, prefix: current.prefix))
            } else {
                segments.append(.verbatim(current.prefix + current.body))
            }
        }
        func verbatimLine(_ line: String) {
            flushParagraph()
            newLine()
            segments.append(.verbatim(line))
        }

        var index = 0
        var inList = false

        // Front matter: only at the very top.
        if let first = lines.first, first.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { let t = $0.trimmingCharacters(in: .whitespaces); return t == "---" || t == "..." }) {
            for line in lines[0...end] { verbatimLine(line) }
            index = end + 1
        }

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if let fence = line.prefixMatch(of: fenceOpen) {
                let marker = fence.output.1
                verbatimLine(line)
                index += 1
                while index < lines.count {
                    let inner = lines[index]
                    verbatimLine(inner)
                    index += 1
                    let closing = inner.trimmingCharacters(in: .whitespaces)
                    if let first = marker.first, closing.count >= marker.count, closing.allSatisfy({ $0 == first }) { break }
                }
                continue
            }
            if trimmed.isEmpty {
                verbatimLine(line)
                inList = false
                index += 1
                continue
            }
            if line.wholeMatch(of: horizontalRule) != nil
                || (paragraph == nil && line.wholeMatch(of: setextUnderline) != nil)
                || line.prefixMatch(of: htmlBlock) != nil
                || line.prefixMatch(of: linkDefinition) != nil {
                verbatimLine(line)
                index += 1
                continue
            }
            // Setext underline right under a paragraph: the paragraph was a heading; keep the underline.
            if paragraph != nil, line.wholeMatch(of: setextUnderline) != nil {
                verbatimLine(line)
                index += 1
                continue
            }
            if let match = line.wholeMatch(of: heading) {
                flushParagraph()
                newLine()
                let body = String(match.output.2)
                if DocumentSegment.hasTranslatableText(body) {
                    segments.append(.text(body, prefix: String(match.output.1)))
                    if let closing = match.output.3 { segments.append(.verbatim(String(closing))) }
                } else {
                    segments.append(.verbatim(line))
                }
                index += 1
                continue
            }
            if line.contains("|"), index + 1 < lines.count,
               lines[index + 1].contains("-"), lines[index + 1].wholeMatch(of: tableSeparator) != nil {
                flushParagraph()
                var row = index
                while row < lines.count, lines[row].contains("|"), !lines[row].trimmingCharacters(in: .whitespaces).isEmpty {
                    newLine()
                    if row == index + 1 {
                        segments.append(.verbatim(lines[row]))
                    } else {
                        appendTableRow(lines[row], to: &segments)
                    }
                    row += 1
                }
                index = row
                continue
            }

            let atColumnZero = !(line.first == " " || line.first == "\t")
            // Indented code, outside of a list.
            if paragraph == nil, !inList, line.hasPrefix("    ") || line.hasPrefix("\t") {
                verbatimLine(line)
                index += 1
                continue
            }

            let prefixMatch = line.prefixMatch(of: blockPrefix)
            var prefix = prefixMatch.map { String($0.output.0) } ?? ""
            var content = prefixMatch.map { String(line[$0.range.upperBound...]) } ?? line
            let quoteDepth = prefix.filter { $0 == ">" }.count
            let startsItem = prefix.firstMatch(of: listMarker) != nil
            if startsItem { inList = true } else if atColumnZero && quoteDepth == 0 { inList = false }
            content = content.trimmingCharacters(in: .whitespaces)
            if var current = paragraph, !startsItem, current.quoteDepth == quoteDepth {
                // Continuation of a wrapped paragraph: joined into one line.
                current.body = joinWrapped(current.body, content)
                paragraph = current
            } else {
                flushParagraph()
                if prefix.isEmpty { prefix = String(line.prefix { $0 == " " || $0 == "\t" }) }
                paragraph = (prefix, quoteDepth, content)
            }
            index += 1
        }
        flushParagraph()
        return segments
    }

    private static func appendTableRow(_ line: String, to segments: inout [DocumentSegment]) {
        // Split at pipes that are not escaped; keep every pipe and every space.
        var cells: [String] = []
        var current = ""
        var previous: Character?
        for character in line {
            if character == "|", previous != "\\" {
                cells.append(current)
                current = ""
            } else {
                current.append(character)
            }
            previous = character
        }
        cells.append(current)
        for (position, cell) in cells.enumerated() {
            if position > 0 { segments.append(.verbatim("|")) }
            let body = cell.trimmingCharacters(in: .whitespaces)
            guard DocumentSegment.hasTranslatableText(body) else {
                if !cell.isEmpty { segments.append(.verbatim(cell)) }
                continue
            }
            let leading = String(cell.prefix { $0 == " " || $0 == "\t" })
            let trailingCount = cell.reversed().prefix { $0 == " " || $0 == "\t" }.count
            segments.append(.text(body, prefix: leading, pairable: false))
            if trailingCount > 0 { segments.append(.verbatim(String(cell.suffix(trailingCount)))) }
        }
    }

    /// Wrapped lines of one paragraph join with a space, except around CJK
    /// text, which has none.
    private static func joinWrapped(_ head: String, _ tail: String) -> String {
        guard let last = head.last, let first = tail.first else { return head + tail }
        let noSpace = SelectionTextChunkerAccess.isCJK(last) || SelectionTextChunkerAccess.isCJK(first)
        return noSpace ? head + tail : head + " " + tail
    }
}

enum SelectionTextChunkerAccess {
    static func isCJK(_ character: Character) -> Bool {
        character.unicodeScalars.contains { (0x3000...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) || (0xFF00...0xFFEF).contains($0.value) }
    }
}
