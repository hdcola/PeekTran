import Foundation

/// Decides whether a recognized table is trustworthy enough to be shown and
/// translated as a table; anything else goes down the ordinary text path,
/// which is always correct if less pretty.
///
/// Merged cells are not trusted: Vision sometimes reports a span on an empty
/// cell that is not merged at all. Every cell is therefore placed by the row
/// and column it starts at and spans are ignored — a real merged cell keeps
/// its text in its first slot and the slots it covers stay empty.
public enum TableReliability {
    public static let minimumRows = 2
    public static let minimumColumns = 2
    /// At least this share of the slots must hold text; a sparse "table" is
    /// more likely a layout the recognizer misread.
    public static let minimumFilledShare = 0.4

    public static func grid(from table: RecognizedTable) -> TableGrid? {
        guard table.rowCount >= minimumRows, table.columnCount >= minimumColumns else { return nil }
        var rows = Array(repeating: Array(repeating: "", count: table.columnCount), count: table.rowCount)
        var seen = Set<[Int]>()
        for cell in table.cells {
            guard (0..<table.rowCount).contains(cell.row), (0..<table.columnCount).contains(cell.column) else { return nil }
            // Two cells claiming one slot: the geometry is not what it seems.
            guard seen.insert([cell.row, cell.column]).inserted else { return nil }
            rows[cell.row][cell.column] = TableCell.normalized(cell.text)
        }
        let filled = rows.flatMap { $0 }.filter { !$0.isEmpty }
        guard filled.count >= minimumRows * minimumColumns,
              Double(filled.count) / Double(table.rowCount * table.columnCount) >= minimumFilledShare
        else { return nil }
        // A wholly empty row or column means a split went in the wrong place.
        guard rows.allSatisfy({ $0.contains { !$0.isEmpty } }) else { return nil }
        guard (0..<table.columnCount).allSatisfy({ column in rows.contains { !$0[column].isEmpty } }) else { return nil }
        // Nothing to translate (all numbers): the plain text path will do.
        guard filled.contains(where: TableCell.isTranslatable) else { return nil }
        return TableGrid(rows: rows)
    }
}

/// The second opinion asked of a table without ruling lines: a second,
/// differently configured text recognition of the same image. The table is
/// only kept when that pass agrees with it.
public enum TableVerifier {
    public static let minimumCharacterAgreement = 0.85
    public static let minimumLineAgreement = 0.85

    /// - Parameters:
    ///   - cells: the table's cell texts.
    ///   - recheckLines: the text lines of the second recognition.
    ///
    /// Two things must hold. The characters found are about the same (the
    /// recognizers read the same words), and nearly every recheck line sits
    /// wholly inside one cell — a line spanning two cells means the second
    /// pass saw words together that the table put in different columns.
    public static func agrees(cells: [String], recheckLines: [String]) -> Bool {
        let cellTexts = cells.map(key).filter { !$0.isEmpty }
        let lines = recheckLines.map(key).filter { !$0.isEmpty }
        guard !cellTexts.isEmpty, !lines.isEmpty else { return false }

        var cellCharacters: [Character: Int] = [:]
        cellTexts.joined().forEach { cellCharacters[$0, default: 0] += 1 }
        var lineCharacters: [Character: Int] = [:]
        lines.joined().forEach { lineCharacters[$0, default: 0] += 1 }
        let overlap = cellCharacters.reduce(0) { $0 + min($1.value, lineCharacters[$1.key] ?? 0) }
        let total = cellCharacters.values.reduce(0, +) + lineCharacters.values.reduce(0, +)
        guard Double(2 * overlap) / Double(total) >= minimumCharacterAgreement else { return false }

        let contained = lines.filter { line in cellTexts.contains { $0.contains(line) } }.count
        return Double(contained) / Double(lines.count) >= minimumLineAgreement
    }

    /// Whether the table's cells hold (nearly) all the text of the image.
    /// Showing only the table when a paragraph sits above or below it would
    /// drop that paragraph, so a selection with more text than the table
    /// goes the text way.
    public static func coversAllText(cells: [String], documentText: String) -> Bool {
        let inCells = cells.map(key).joined()
        let inDocument = key(documentText)
        guard !inCells.isEmpty else { return false }
        var available: [Character: Int] = [:]
        inCells.forEach { available[$0, default: 0] += 1 }
        var extra = 0
        for character in inDocument {
            if let left = available[character], left > 0 { available[character] = left - 1 } else { extra += 1 }
        }
        return Double(extra) <= Double(inCells.count) * maximumOutsideShare
    }

    /// Text beyond the cells' own that is still put down to recognition noise.
    public static let maximumOutsideShare = 0.15

    /// Letters and digits only, lowercased: spacing and punctuation are
    /// where two recognitions of the same text most often differ.
    private static func key(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }
}
