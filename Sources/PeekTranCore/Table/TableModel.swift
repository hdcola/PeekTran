import Foundation

/// One cell as Vision's table recognizer reported it: the row and column it
/// starts at (a merged cell's span is deliberately not carried — see
/// `TableReliability`) and its text.
public struct RecognizedTableCell: Equatable, Sendable {
    public let row: Int
    public let column: Int
    public let text: String

    public init(row: Int, column: Int, text: String) {
        self.row = row
        self.column = column
        self.text = text
    }
}

/// A table found in a screenshot, before anyone has decided to trust it.
public struct RecognizedTable: Equatable, Sendable {
    public let rowCount: Int
    public let columnCount: Int
    public let cells: [RecognizedTableCell]
    /// Whether the image shows ruling lines (`RuleLineDetector`). A table
    /// without them is only the recognizer's guess from how the words line up.
    public let hasRuleLines: Bool

    public init(rowCount: Int, columnCount: Int, cells: [RecognizedTableCell], hasRuleLines: Bool) {
        self.rowCount = rowCount
        self.columnCount = columnCount
        self.cells = cells
        self.hasRuleLines = hasRuleLines
    }
}

/// A trusted rectangular table: every cell is one line of text (line breaks
/// inside a cell become spaces), empty cells are empty strings.
public struct TableGrid: Equatable, Sendable {
    public let rows: [[String]]

    public init(rows: [[String]]) {
        self.rows = rows
    }

    public var rowCount: Int { rows.count }
    public var columnCount: Int { rows.first?.count ?? 0 }
}

public enum TableCellState: Equatable, Sendable {
    /// Not translated yet (the original text is shown).
    case pending
    case translated
    /// Left as it is on purpose: empty, or a number or symbol.
    case kept
    /// Its batch failed; the original text is shown.
    case failed
}

public struct TableCellResult: Equatable, Sendable {
    public var text: String
    public var state: TableCellState

    public init(text: String, state: TableCellState) {
        self.text = text
        self.state = state
    }
}

/// What the panel shows for a translated table, filled in as batches finish.
public struct TranslatedTable: Equatable, Sendable {
    public var cells: [[TableCellResult]]

    public init(cells: [[TableCellResult]]) {
        self.cells = cells
    }

    public init(original grid: TableGrid) {
        cells = grid.rows.map { row in
            row.map { TableCellResult(text: $0, state: TableCell.isTranslatable($0) ? .pending : .kept) }
        }
    }

    public var rows: [[String]] { cells.map { $0.map(\.text) } }
    public var failedCount: Int { cells.reduce(0) { $0 + $1.filter { $0.state == .failed }.count } }
}

public enum TableCell {
    /// Empty cells and cells with no letter in them (numbers, prices,
    /// percentages, dates, single symbols) are copied, not translated:
    /// there is nothing to translate and a model asked to "translate" `3`
    /// may answer with something else. A single CJK character is a letter.
    public static func isTranslatable(_ text: String) -> Bool {
        text.contains { $0.isLetter }
    }

    /// One line, single spaces: a cell is one translation unit and a TSV
    /// field, so line breaks and tabs inside it are only layout.
    public static func normalized(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
