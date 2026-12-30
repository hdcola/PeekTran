import Foundation

/// Translates a table cell by cell and puts each translation back in the
/// cell's own position.
///
/// Structure never depends on the model: every cell is its own
/// `TranslationRequest`, so a backend that would mangle a TSV or a JSON
/// answer (the local model, Apple Translation) cannot move text between
/// cells. Cells are grouped into batches of whole rows; a failure inside a
/// batch leaves that batch's remaining cells in their original text and the
/// next batch is still tried.
public enum TableTranslationRunner {
    /// Cells per batch (rows are kept whole, so a wide row can exceed it).
    public static let defaultBatchSize = 24
    /// A dead backend (no model, no network) fails every cell the same way;
    /// stop asking after this many failed batches in a row.
    public static let maximumConsecutiveFailures = 3

    public struct Outcome: Equatable, Sendable {
        public var translated = 0
        public var failed = 0
        /// The first error that made a batch fail, for the message shown
        /// when nothing at all could be translated.
        public var firstFailure: String?
    }

    public struct CellUpdate: Sendable {
        public let row: Int
        public let column: Int
        public let text: String
        public let state: TableCellState
    }

    /// Groups the positions of translatable cells into batches of whole rows.
    static func batches(of grid: TableGrid, size: Int) -> [[(row: Int, column: Int)]] {
        var result: [[(row: Int, column: Int)]] = []
        var current: [(row: Int, column: Int)] = []
        for (r, row) in grid.rows.enumerated() {
            for (c, text) in row.enumerated() where TableCell.isTranslatable(text) {
                current.append((r, c))
            }
            if current.count >= size {
                result.append(current)
                current = []
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// `onUpdate` is called on the main actor once per finished or failed
    /// cell, in order. Throws `CancellationError` when cancelled.
    @MainActor
    public static func run(
        grid: TableGrid, translator: TextTranslator, sourceCode: String?, targetCode: String,
        batchSize: Int = defaultBatchSize, onUpdate: (CellUpdate) -> Void
    ) async throws -> Outcome {
        var outcome = Outcome()
        // The same text (a repeated "Yes", a column of units) is translated once.
        var known: [String: String] = [:]
        var consecutiveFailures = 0
        let batches = batches(of: grid, size: batchSize)
        for (index, batch) in batches.enumerated() {
            var failedHere = false
            for position in batch {
                try Task.checkCancellation()
                let original = grid.rows[position.row][position.column]
                if failedHere {
                    outcome.failed += 1
                    onUpdate(CellUpdate(row: position.row, column: position.column, text: original, state: .failed))
                    continue
                }
                if let text = known[original] {
                    outcome.translated += 1
                    onUpdate(CellUpdate(row: position.row, column: position.column, text: text, state: .translated))
                    continue
                }
                do {
                    let request = TranslationRequest(text: original, sourceCode: sourceCode, targetCode: targetCode)
                    let translated = TableCell.normalized(try await translator.translate(request))
                    known[original] = translated
                    outcome.translated += 1
                    onUpdate(CellUpdate(row: position.row, column: position.column, text: translated, state: .translated))
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if Task.isCancelled { throw CancellationError() }
                    failedHere = true
                    if outcome.firstFailure == nil {
                        outcome.firstFailure = (error as? TranslationError)?.message ?? error.localizedDescription
                    }
                    outcome.failed += 1
                    onUpdate(CellUpdate(row: position.row, column: position.column, text: original, state: .failed))
                }
            }
            consecutiveFailures = failedHere ? consecutiveFailures + 1 : 0
            if consecutiveFailures >= maximumConsecutiveFailures {
                for position in batches[(index + 1)...].joined() {
                    outcome.failed += 1
                    let original = grid.rows[position.row][position.column]
                    onUpdate(CellUpdate(row: position.row, column: position.column, text: original, state: .failed))
                }
                break
            }
        }
        return outcome
    }
}
