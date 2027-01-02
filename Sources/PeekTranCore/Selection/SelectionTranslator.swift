import Combine
import Foundation

/// State and orchestration behind the translation panel (select-to-translate,
/// screenshot OCR, double ⌘C) — modeled on Cida's panel and ported from
/// OmniVoice's `SelectionTranslator`, with the engine choice replaced by a
/// `TextTranslatorProvider` (custom API today; local model and shared node
/// slot in behind the same protocol).
///
/// Translation runs paragraph by paragraph (`SelectionTextChunker`) and
/// `resultText` grows as each one finishes — and, when the backend can
/// stream and `StreamingPreference` is on, within a paragraph as its text is
/// produced. The panel only ever sees `resultText` replaced by a longer
/// version of itself while translating; the final text replaces the last
/// partial one, and a stopped or failed translation keeps what was shown.
@MainActor
public final class SelectionTranslator: ObservableObject {
    public enum Phase: Equatable {
        case idle
        case translating
        case completed
        case failed(String)
    }

    /// The text in the panel's editable source pane.
    @Published public var sourceText: String = ""
    @Published public private(set) var resultText: String = ""
    @Published public private(set) var phase: Phase = .idle
    /// The detected language of the text last translated — nil before the
    /// first translation or when detection gave up.
    @Published public private(set) var detectedSourceCode: String?
    /// Where the last translation went (the automatic direction, unless
    /// `targetOverrideCode` said otherwise).
    @Published public private(set) var targetCode: String
    /// Picked from the panel's target menu — wins over the automatic
    /// direction until the next selection is brought in (`load(_:)`).
    @Published public var targetOverrideCode: String?
    /// The source text `resultText` was translated from, so the panel can
    /// flag a result as stale once the user edits the source.
    @Published public private(set) var translatedSourceText: String?
    /// Bumped each time a translation runs to its end (not when it is
    /// stopped or fails) — what "read the translation aloud once it's
    /// done" listens for.
    @Published public private(set) var finishedTranslationCount = 0
    /// Set while the panel shows a screenshot table (`load(table:)`) — the
    /// cells as they are translated, each in its own position. `resultText`
    /// then holds the same table as TSV.
    @Published public private(set) var translatedTable: TranslatedTable?

    /// The table whose TSV is in the source pane. Editing the source drops
    /// it: the edited text is translated as ordinary text.
    private var sourceTable: TableGrid?

    /// The user's languages.
    public let languages: LanguagePreferences
    private var languagesObserver: AnyCancellable?
    public var myLanguageCode: String {
        get { languages.myLanguageCode }
        set { languages.myLanguageCode = newValue }
    }
    public var foreignLanguageCode: String {
        get { languages.foreignLanguageCode }
        set { languages.foreignLanguageCode = newValue }
    }

    /// The user pressed Stop while a translation was running: what `resultText`
    /// holds (possibly nothing) is not the whole translation. Cleared by the
    /// next translation; lets the panel say "Stopped" rather than look stuck.
    @Published public private(set) var wasStopped = false

    public var isBusy: Bool { phase == .translating }

    /// True once `sourceText` no longer matches what `resultText` was
    /// translated from.
    public var isResultStale: Bool {
        guard let translatedSourceText, !resultText.isEmpty else { return false }
        return translatedSourceText != sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct Job {
        let generation: Int
        let pieces: [SelectionTextPiece]
        let sourceCode: String?
        let targetCode: String
        let streams: Bool
    }

    private let provider: TextTranslatorProvider
    private let streamingEnabled: @Sendable () -> Bool
    /// Bumped by every `translate()`/`cancel()` — a job that finds it
    /// changed stops without touching the published state.
    private var generation = 0
    private var task: Task<Void, Never>?

    public init(
        provider: TextTranslatorProvider, languages: LanguagePreferences? = nil,
        streamingEnabled: @escaping @Sendable () -> Bool = { StreamingPreference.isEnabled() }
    ) {
        self.provider = provider
        self.streamingEnabled = streamingEnabled
        let languages = languages ?? LanguagePreferences()
        self.languages = languages
        targetCode = languages.myLanguageCode
        languagesObserver = languages.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    /// Brings a new selection/OCR result into the source pane and
    /// translates it. The same text as last time keeps the existing result
    /// (Cida's "same selection is a no-op"), so re-summoning the panel over
    /// an unchanged selection is instant.
    public func load(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if trimmed == translatedSourceText, trimmed == sourceText, phase == .completed || isBusy { return }
        sourceTable = nil
        sourceText = trimmed
        targetOverrideCode = nil
        translate()
    }

    /// Brings a table recognized in a screenshot into the panel and
    /// translates it cell by cell. The source pane holds the original
    /// table as TSV.
    public func load(table: TableGrid) {
        let tsv = TableExport.tsv(table.rows)
        if table == sourceTable, tsv == translatedSourceText, tsv == sourceText, phase == .completed || isBusy { return }
        sourceTable = table
        sourceText = tsv
        targetOverrideCode = nil
        translate()
    }

    /// Translates `sourceText` from scratch, cancelling whatever was running.
    public func translate() {
        cancel()
        let text = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        let detected = SelectionLanguageDirection.detectLanguageCode(
            of: text, myLanguageCode: myLanguageCode, foreignLanguageCode: foreignLanguageCode
        )
        let target = targetOverrideCode ?? SelectionLanguageDirection.targetCode(
            forDetected: detected, myLanguageCode: myLanguageCode, foreignLanguageCode: foreignLanguageCode
        )
        detectedSourceCode = detected
        targetCode = target
        translatedSourceText = text
        resultText = ""
        wasStopped = false
        // An unedited table source stays a table; an edit makes it text.
        let table = sourceTable.flatMap { TableExport.tsv($0.rows) == text ? $0 : nil }
        if table == nil { sourceTable = nil }
        translatedTable = nil

        let translator: TextTranslator
        // Busy already: building the translator may put up a question about the
        // saved key, and the panel must not treat itself as idle meanwhile.
        phase = .translating
        let asked = generation
        do {
            translator = try provider.makeTranslator()
        } catch let error as TranslationError where error == .notConfigured {
            phase = .failed(String(localized: "No translation backend is set up yet. Configure one in Settings → Translation Backend."))
            return
        } catch {
            phase = .failed(String(localized: "Translation failed: \(error.localizedDescription)"))
            return
        }
        // A newer translation was started while a question was on screen.
        guard asked == generation else { return }

        if let table {
            // The whole table's text decides the direction: a short cell
            // alone often cannot be told apart from another language.
            phase = .translating
            let generation = self.generation
            task = Task { [weak self] in
                await self?.runTable(table, generation: generation, sourceCode: detected, targetCode: target, with: translator)
            }
            return
        }

        let job = Job(
            generation: generation, pieces: SelectionTextChunker.pieces(of: text),
            sourceCode: detected, targetCode: target, streams: streamingEnabled()
        )
        phase = .translating
        task = Task { [weak self] in
            await self?.run(job, with: translator)
        }
    }

    /// The Stop button: like `cancel()`, and remembers that the user did it.
    public func stop() {
        let wasRunning = isBusy
        cancel()
        wasStopped = wasRunning
    }

    /// Stops the running translation, keeping whatever already finished.
    public func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        if isBusy {
            phase = resultText.isEmpty ? .idle : .completed
        }
    }

    /// One paragraph. With streaming, `resultText` follows the partial text as
    /// it arrives: updates are queued in order and applied on the main actor
    /// (never after the job was superseded); the returned final text replaces
    /// the last partial one.
    private func translateText(
        _ request: TranslationRequest, job: Job, with translator: TextTranslator, soFar: String
    ) async throws -> String {
        guard job.streams else { return try await translator.translate(request) }
        let (partials, continuation) = AsyncStream<String>.makeStream()
        let follower = Task { @MainActor [weak self] in
            for await partial in partials {
                guard let self, job.generation == self.generation else { return }
                self.resultText = soFar + partial
            }
        }
        do {
            let final = try await translator.translateStreaming(request) { continuation.yield($0) }
            continuation.finish()
            await follower.value
            return final
        } catch {
            continuation.finish()
            await follower.value
            throw error
        }
    }

    private func run(_ job: Job, with translator: TextTranslator) async {
        var output = ""
        for piece in job.pieces {
            guard job.generation == generation, !Task.isCancelled else { return }
            switch piece {
            case .verbatim(let text):
                output += text
            case .softBreak:
                if !SelectionLanguageDirection.joinsWithoutSpaces(job.targetCode) { output += " " }
            case .text(let text):
                do {
                    let request = TranslationRequest(text: text, sourceCode: job.sourceCode, targetCode: job.targetCode)
                    output += try await translateText(request, job: job, with: translator, soFar: output)
                } catch {
                    guard job.generation == generation, !(error is CancellationError) else { return }
                    let reason = (error as? TranslationError)?.message ?? error.localizedDescription
                    phase = .failed(String(localized: "Translation failed: \(reason)"))
                    return
                }
                guard job.generation == generation else { return }
                resultText = output
            }
        }
        guard job.generation == generation else { return }
        resultText = output.trimmingCharacters(in: .whitespacesAndNewlines)
        phase = .completed
        finishedTranslationCount += 1
    }

    private func runTable(
        _ grid: TableGrid, generation: Int, sourceCode: String?, targetCode: String, with translator: TextTranslator
    ) async {
        var table = TranslatedTable(original: grid)
        translatedTable = table
        resultText = TableExport.tsv(table.rows)
        do {
            let outcome = try await TableTranslationRunner.run(
                grid: grid, translator: translator, sourceCode: sourceCode, targetCode: targetCode
            ) { [weak self] update in
                guard let self, generation == self.generation else { return }
                table.cells[update.row][update.column] = TableCellResult(text: update.text, state: update.state)
                self.translatedTable = table
                self.resultText = TableExport.tsv(table.rows)
            }
            guard generation == self.generation else { return }
            if outcome.translated == 0, outcome.failed > 0 {
                translatedTable = nil
                resultText = ""
                phase = .failed(String(localized: "Translation failed: \(outcome.firstFailure ?? "")"))
                return
            }
            resultText = TableExport.tsv(table.rows)
            phase = .completed
            finishedTranslationCount += 1
        } catch {
            // Cancelled (Stop, a new translation): keep what was filled in.
        }
    }
}
