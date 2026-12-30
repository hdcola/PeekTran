import Foundation
import Testing
@testable import PeekTranCore

/// Answers `"<target>:<text>"`; fails for the texts in `failing`.
private final class CellTranslator: TextTranslator, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [TranslationRequest] = []
    var failing: Set<String> = []
    var failAll = false
    var requests: [TranslationRequest] { lock.withLock { stored } }

    func translate(_ request: TranslationRequest) async throws -> String {
        lock.withLock { stored.append(request) }
        if failAll || failing.contains(request.text) { throw TranslationError.notConfigured }
        return "T(\(request.text))"
    }
}

private struct Provider: TextTranslatorProvider {
    let translator: CellTranslator
    func makeTranslator() throws -> TextTranslator { translator }
}

@MainActor
@Suite struct TableTranslationRunnerTests {
    private let grid = TableGrid(rows: [["Name", "Qty", "Note"], ["Apple", "3", "fresh"], ["Pear", "1.20", ""]])

    private func run(_ grid: TableGrid, _ fake: CellTranslator, batchSize: Int = 24) async throws -> (TableTranslationRunner.Outcome, [[TableCellResult]]) {
        var table = TranslatedTable(original: grid)
        let outcome = try await TableTranslationRunner.run(
            grid: grid, translator: fake, sourceCode: "en-US", targetCode: "zh-CN", batchSize: batchSize
        ) { update in table.cells[update.row][update.column] = TableCellResult(text: update.text, state: update.state) }
        return (outcome, table.cells)
    }

    @Test func fillsEachTranslationBackInItsOwnPosition() async throws {
        let (outcome, cells) = try await run(grid, CellTranslator())
        #expect(outcome.translated == 6 && outcome.failed == 0)
        #expect(cells.map { $0.map(\.text) } == [["T(Name)", "T(Qty)", "T(Note)"], ["T(Apple)", "3", "T(fresh)"], ["T(Pear)", "1.20", ""]])
    }

    @Test func numbersAndEmptyCellsAreNeverSent() async throws {
        let fake = CellTranslator()
        let (_, cells) = try await run(grid, fake)
        #expect(Set(fake.requests.map(\.text)) == ["Name", "Qty", "Note", "Apple", "fresh", "Pear"])
        #expect(cells[1][1] == TableCellResult(text: "3", state: .kept))
        #expect(cells[2][2] == TableCellResult(text: "", state: .kept))
        #expect(fake.requests.allSatisfy { $0.sourceCode == "en-US" && $0.targetCode == "zh-CN" })
    }

    @Test func repeatedTextIsTranslatedOnce() async throws {
        let fake = CellTranslator()
        let repeated = TableGrid(rows: [["Item", "Yes"], ["A", "Yes"], ["B", "Yes"]])
        let (outcome, cells) = try await run(repeated, fake)
        #expect(fake.requests.filter { $0.text == "Yes" }.count == 1)
        #expect(outcome.translated == 6)
        #expect(cells[2][1].text == "T(Yes)")
    }

    @Test func aFailedBatchKeepsItsOriginalsAndTheNextBatchStillRuns() async throws {
        let fake = CellTranslator()
        fake.failing = ["Apple"]
        // Batches of whole rows: [header row], [Apple row], [Pear row].
        let (outcome, cells) = try await run(grid, fake, batchSize: 2)
        #expect(cells[0][0].state == .translated)
        #expect(cells[1][0] == TableCellResult(text: "Apple", state: .failed))
        // "fresh" came after "Apple" in the same batch, so it was not tried.
        #expect(cells[1][2] == TableCellResult(text: "fresh", state: .failed))
        #expect(cells[2][0] == TableCellResult(text: "T(Pear)", state: .translated))
        #expect(outcome.translated == 4 && outcome.failed == 2)
        #expect(!fake.requests.map(\.text).contains("fresh"))
    }

    @Test func stopsAskingAfterThreeFailedBatchesInARow() async throws {
        let fake = CellTranslator()
        fake.failAll = true
        let rows = (0..<8).map { ["w\($0)a", "w\($0)b"] }
        let (outcome, cells) = try await run(TableGrid(rows: rows), fake, batchSize: 2)
        #expect(fake.requests.count == 3)
        #expect(outcome.translated == 0 && outcome.failed == 16)
        #expect(cells.flatMap { $0 }.allSatisfy { $0.state == .failed })
        #expect(outcome.firstFailure != nil)
    }

    @Test func batchesKeepRowsWhole() {
        let wide = TableGrid(rows: [["a", "b", "c"], ["d", "e", "f"], ["g", "h", "i"]])
        let batches = TableTranslationRunner.batches(of: wide, size: 4)
        #expect(batches.map(\.count) == [6, 3])
    }

    @Test func cancellationThrows() async {
        let task = Task { @MainActor in
            try await TableTranslationRunner.run(grid: grid, translator: CellTranslator(), sourceCode: "en-US", targetCode: "zh-CN") { _ in }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }
}

@MainActor
@Suite struct SelectionTranslatorTableTests {
    private let grid = TableGrid(rows: [["Name", "Qty"], ["Apple", "3"], ["Banana", "12"]])

    private func make(_ fake: CellTranslator) -> SelectionTranslator {
        SelectionTranslator(provider: Provider(translator: fake), languages: LanguagePreferences(defaults: makeTestDefaults()))
    }

    private func settled(_ translator: SelectionTranslator) async {
        for _ in 0..<400 where translator.isBusy { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func translatesATableIntoATableAndTsv() async {
        let translator = make(CellTranslator())
        translator.load(table: grid)
        await settled(translator)
        #expect(translator.phase == .completed)
        #expect(translator.sourceText == "Name\tQty\nApple\t3\nBanana\t12")
        #expect(translator.translatedTable?.rows == [["T(Name)", "T(Qty)"], ["T(Apple)", "3"], ["T(Banana)", "12"]])
        #expect(translator.resultText == "T(Name)\tT(Qty)\nT(Apple)\t3\nT(Banana)\t12")
        #expect(translator.finishedTranslationCount == 1)
    }

    @Test func partialFailureStillCompletesAndCountsTheCells() async {
        let fake = CellTranslator()
        fake.failing = ["Banana"]
        let translator = make(fake)
        translator.load(table: TableGrid(rows: [["Name", "Qty"], ["Apple", "3"], ["Banana", "12"], ["Pear", "5"]]))
        await settled(translator)
        // One batch holds all four rows (<24 cells); Banana fails, Pear is not tried.
        #expect(translator.phase == .completed)
        #expect(translator.translatedTable?.failedCount == 2)
        #expect(translator.translatedTable?.rows[2] == ["Banana", "12"])
    }

    @Test func nothingTranslatedIsAnError() async {
        let fake = CellTranslator()
        fake.failAll = true
        let translator = make(fake)
        translator.load(table: grid)
        await settled(translator)
        guard case .failed = translator.phase else { Issue.record("expected .failed, got \(translator.phase)"); return }
        #expect(translator.translatedTable == nil)
        #expect(translator.resultText.isEmpty)
    }

    @Test func editingTheSourceTranslatesItAsPlainText() async {
        let translator = make(CellTranslator())
        translator.load(table: grid)
        await settled(translator)
        translator.sourceText = "Hello there."
        translator.translate()
        await settled(translator)
        #expect(translator.translatedTable == nil)
        #expect(translator.resultText == "T(Hello there.)")
    }

    @Test func translatingTheUnchangedSourceAgainStaysATable() async {
        let fake = CellTranslator()
        let translator = make(fake)
        translator.load(table: grid)
        await settled(translator)
        translator.translate()
        await settled(translator)
        #expect(translator.translatedTable != nil)
        #expect(fake.requests.count == 8)
    }

    @Test func loadingPlainTextAfterATableClearsTheTable() async {
        let translator = make(CellTranslator())
        translator.load(table: grid)
        await settled(translator)
        translator.load("Some ordinary text.")
        await settled(translator)
        #expect(translator.translatedTable == nil)
    }

    @Test func theSourceLanguageIsDetectedFromTheWholeTable() async {
        let fake = CellTranslator()
        let translator = make(fake)
        translator.load(table: TableGrid(rows: [["名称", "数量"], ["苹果", "3"], ["香蕉", "12"]]))
        await settled(translator)
        #expect(translator.targetCode == "en-US")
        #expect(fake.requests.allSatisfy { $0.targetCode == "en-US" })
        #expect(Set(fake.requests.map(\.sourceCode)).count == 1)
    }
}
