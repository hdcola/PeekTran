import Combine
import Foundation

/// One document being translated: reads and parses the file, runs
/// `DocumentTranslationRunner`, keeps progress in a `DocumentJobStore`, and
/// writes the result beside the original when the user asks (`save`): as the
/// translation alone or as a bilingual file, either or both, without translating
/// again. The window observes it.
///
/// The file is read when the job is made and nothing is translated until `start()`,
/// so the window can show the direction first; `setSource` / `setTarget` change it
/// (a translation in another direction is another saved progress, never reused).
@MainActor
public final class DocumentTranslationJob: ObservableObject {
    public nonisolated static let maximumBytes = 10 * 1024 * 1024

    public enum Phase: Equatable {
        /// The file is read; waiting for the user to start.
        case idle
        case translating
        /// Every paragraph was tried; `failed` of them keep their original text. Nothing is written
        /// until the user saves.
        case translated(failed: Int)
        /// The run stopped before the end (backend failing, or the user stopped it).
        case stopped(reason: String?)
        case failed(String)
    }

    public let sourceURL: URL
    public let format: DocumentFormat
    public private(set) var segments: [DocumentSegment] = []
    @Published public private(set) var phase: Phase = .idle
    /// Translatable segments finished (translated, or found in saved progress) / all of them.
    @Published public private(set) var done = 0
    @Published public private(set) var failed = 0
    @Published public private(set) var resumedFromSavedProgress = 0
    /// The files written so far, by kind.
    @Published public private(set) var saved: [DocumentOutput.Kind: URL] = [:]
    public private(set) var total = 0
    /// What the document's text was recognised as (nil when it could not be told).
    public let detectedSourceCode: String?
    /// The language the text is read as: the one the user chose, else the recognised one.
    @Published public private(set) var sourceCode: String?
    @Published public private(set) var targetCode: String
    @Published public private(set) var chosenSourceCode: String?

    private var translations: [Int: String] = [:]
    private var usesCRLF = false
    private var docx: DocxPackage?
    private var epub: EpubPackage?
    private var store: DocumentJobStore
    private let identityText: String
    private let storeRoot: URL
    private let provider: TextTranslatorProvider
    private let backendIdentity: String
    private let maxConcurrency: Int
    private var task: Task<Void, Never>?
    private let beforeEach: (@Sendable () async -> Void)?
    private let retryDelay: TimeInterval

    /// A file read and parsed, ready to become a job. Made off the main thread by `readSource`.
    public struct LoadedSource: @unchecked Sendable {
        let url: URL
        let format: DocumentFormat
        let segments: [DocumentSegment]
        let docx: DocxPackage?
        var epub: EpubPackage? = nil
        let usesCRLF: Bool
        let identity: String
    }

    /// Reads and parses a file. Touches no job state, so it may run on any thread; a PDF read checks
    /// for cancellation between pages (throws `CancellationError`).
    public nonisolated static func readSource(_ sourceURL: URL) throws -> LoadedSource {
        guard let format = DocumentFormat(fileExtension: sourceURL.pathExtension) else {
            throw DocumentError.unsupportedFormat(sourceURL.pathExtension)
        }
        if format == .docx {
            let package = try DocxPackage.open(sourceURL)
            return LoadedSource(url: sourceURL, format: format, segments: package.segments, docx: package, usesCRLF: false,
                                identity: package.segments.map(\.body).joined(separator: "\u{1}"))
        } else if format == .epub {
            let package = try EpubPackage.open(sourceURL)
            return LoadedSource(url: sourceURL, format: format, segments: package.segments, docx: nil, epub: package, usesCRLF: false,
                                identity: package.segments.map(\.body).joined(separator: "\u{1}"))
        } else if format == .pdf {
            let segments = try PDFTextReader.read(sourceURL).segments
            return LoadedSource(url: sourceURL, format: format, segments: segments, docx: nil, usesCRLF: false,
                                identity: segments.map(\.body).joined(separator: "\u{1}"))
        }
        let size = (try? sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size > maximumBytes { throw DocumentError.tooLarge(maximumBytes / 1024 / 1024) }
        guard let raw = (try? String(contentsOf: sourceURL, encoding: .utf8))
            ?? (try? String(contentsOf: sourceURL, encoding: .utf16)) else { throw DocumentError.unreadable }
        if raw.unicodeScalars.contains(where: { $0.value == 0 }) { throw DocumentError.unreadable }
        let normalized = DocumentText.normalized(raw.hasPrefix("\u{FEFF}") ? String(raw.dropFirst()) : raw)
        guard !normalized.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw DocumentError.empty }
        return LoadedSource(url: sourceURL, format: format, segments: DocumentParser.parse(normalized.text, format: format),
                            docx: nil, usesCRLF: normalized.usesCRLF, identity: normalized.text)
    }

    /// Reads the file on a background thread and makes the job; the caller's task being cancelled
    /// cancels the read and throws `CancellationError`. Nothing is left behind when it does.
    public static func load(
        sourceURL: URL, provider: TextTranslatorProvider, languages: LanguagePreferences,
        targetOverrideCode: String? = nil, lastTargetCode: String? = nil, backendIdentity: String, maxConcurrency: Int,
        storeRoot: URL = DocumentJobStore.defaultRoot,
        retryDelay: TimeInterval = 2, beforeEach: (@Sendable () async -> Void)? = nil
    ) async throws -> DocumentTranslationJob {
        let reader = Task.detached(priority: .userInitiated) { try readSource(sourceURL) }
        let source = try await withTaskCancellationHandler { try await reader.value } onCancel: { reader.cancel() }
        try Task.checkCancellation()
        return try await DocumentTranslationJob(
            source: source, provider: provider, languages: languages, targetOverrideCode: targetOverrideCode,
            lastTargetCode: lastTargetCode, backendIdentity: backendIdentity, maxConcurrency: maxConcurrency,
            storeRoot: storeRoot, retryDelay: retryDelay, beforeEach: beforeEach)
    }

    /// Reads and parses `sourceURL` (on the calling thread); throws `DocumentError` when it cannot be translated.
    public convenience init(
        sourceURL: URL, provider: TextTranslatorProvider, languages: LanguagePreferences,
        targetOverrideCode: String? = nil, lastTargetCode: String? = nil, backendIdentity: String, maxConcurrency: Int,
        storeRoot: URL = DocumentJobStore.defaultRoot,
        retryDelay: TimeInterval = 2, beforeEach: (@Sendable () async -> Void)? = nil
    ) throws {
        try self.init(
            source: Self.readSource(sourceURL), provider: provider, languages: languages, targetOverrideCode: targetOverrideCode,
            lastTargetCode: lastTargetCode, backendIdentity: backendIdentity, maxConcurrency: maxConcurrency,
            storeRoot: storeRoot, retryDelay: retryDelay, beforeEach: beforeEach)
    }

    init(
        source: LoadedSource, provider: TextTranslatorProvider, languages: LanguagePreferences,
        targetOverrideCode: String? = nil, lastTargetCode: String? = nil, backendIdentity: String, maxConcurrency: Int,
        storeRoot: URL = DocumentJobStore.defaultRoot,
        retryDelay: TimeInterval = 2, beforeEach: (@Sendable () async -> Void)? = nil
    ) throws {
        let sourceURL = source.url
        self.sourceURL = sourceURL
        self.format = source.format
        self.provider = provider
        self.backendIdentity = backendIdentity
        self.maxConcurrency = maxConcurrency
        self.storeRoot = storeRoot
        self.beforeEach = beforeEach
        self.retryDelay = retryDelay
        self.docx = source.docx
        self.epub = source.epub
        self.segments = source.segments
        self.usesCRLF = source.usesCRLF
        let identity = source.identity
        total = segments.filter(\.isTranslatable).count
        guard total > 0 else { throw DocumentError.nothingToTranslate }

        // One verdict for the whole document, from its own text: a mixed
        // document must not flip direction paragraph by paragraph.
        let sample = String(segments.filter(\.isTranslatable).map(\.body).joined(separator: "\n").prefix(4000))
        let detected = SelectionLanguageDirection.detectLanguageCode(
            of: sample, myLanguageCode: languages.myLanguageCode, foreignLanguageCode: languages.foreignLanguageCode)
        detectedSourceCode = detected
        sourceCode = detected
        targetCode = targetOverrideCode ?? DocumentLanguages.defaultTarget(
            detected: detected, my: languages.myLanguageCode, foreign: languages.foreignLanguageCode, lastTarget: lastTargetCode)
        identityText = identity
        store = DocumentJobStore(root: storeRoot, identity: "", sourceName: sourceURL.lastPathComponent)
        rebuildStore()
        loadSavedProgress()
    }

    // MARK: - Direction

    /// The source language the user picked (`nil`: the recognised one). Does nothing while running.
    public func setSource(_ code: String?) {
        guard !isRunning, code != chosenSourceCode else { return }
        chosenSourceCode = code
        sourceCode = code ?? detectedSourceCode
        directionChanged()
    }

    /// The language to translate into. Does nothing while running.
    public func setTarget(_ code: String) {
        guard !isRunning, code != targetCode else { return }
        targetCode = code
        directionChanged()
    }

    /// Source and target are the same language: there is nothing to translate.
    public var directionError: DocumentError? {
        guard let sourceCode, SelectionLanguageDirection.isSameLanguage(sourceCode, targetCode) else { return nil }
        return .sameLanguage
    }

    private func rebuildStore() {
        store = DocumentJobStore(
            root: storeRoot,
            identity: [DocumentJobStore.hash(identityText), sourceCode ?? "", targetCode, backendIdentity].joined(separator: "\u{1}"),
            sourceName: sourceURL.lastPathComponent,
            details: .init(sourcePath: sourceURL.path, sourceCode: sourceCode, targetCode: targetCode, backendIdentity: backendIdentity))
    }

    /// Another direction starts from what is saved for that direction, not from what was translated.
    private func directionChanged() {
        rebuildStore()
        translations = [:]
        done = 0
        failed = 0
        resumedFromSavedProgress = 0
        saved = [:]
        phase = .idle
        loadSavedProgress()
    }

    /// Takes in what an earlier run of this document (same direction and backend) saved. When that is
    /// all of it, the translation is ready to save without translating again.
    private func loadSavedProgress() {
        guard store.count > 0 else { return }
        var found: [Int: String] = [:]
        for (index, segment) in segments.enumerated() where segment.isTranslatable {
            let key = DocumentJobStore.key(body: segment.body, sourceCode: sourceCode, targetCode: targetCode, backend: backendIdentity)
            if let text = store.lookup(key) { found[index] = text }
        }
        guard !found.isEmpty else { return }
        translations = found
        done = found.count
        resumedFromSavedProgress = found.count
        if found.count == total { phase = .translated(failed: 0) }
    }

    /// Every file type has a bilingual version (Word: the translated paragraph after the original).
    public var supportsBilingual: Bool { true }

    public var isRunning: Bool { phase == .translating }
    /// Characters that will be translated, for the "this much goes to the service" notice.
    public var characterCount: Int { segments.filter(\.isTranslatable).reduce(0) { $0 + $1.body.count } }
    /// Progress saved by an earlier run of this document is on disk.
    public var hasSavedProgress: Bool { store.count > 0 }

    public func start() {
        guard !isRunning else { return }
        let translator: TextTranslator
        do {
            translator = try provider.makeTranslator()
        } catch let error as TranslationError where error == .notConfigured {
            phase = .failed(String(localized: "No translation backend is set up yet. Configure one in Settings → Translation Backend."))
            return
        } catch {
            phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            return
        }
        if let problem = directionError {
            phase = .failed(problem.errorDescription ?? "")
            return
        }
        translations = [:]
        done = 0
        failed = 0
        resumedFromSavedProgress = 0
        saved = [:]
        phase = .translating
        task = Task { [weak self] in
            await self?.run(with: translator)
        }
    }

    /// Stops the run. `keepProgress: false` also deletes what was saved.
    public func cancel(keepProgress: Bool = true) {
        let wasRunning = isRunning
        task?.cancel()
        task = nil
        if !keepProgress { store.delete() }
        if wasRunning { phase = .stopped(reason: nil) }
    }

    /// Something to save: a finished or stopped run with at least one translated paragraph.
    public var canSave: Bool { !isRunning && !translations.isEmpty }

    /// Every file type has both outputs (a Word file's bilingual version repeats each translated paragraph
    /// after the original, in the same style).
    public func supports(_ kind: DocumentOutput.Kind) -> Bool { true }

    /// A translation that was made and not written anywhere yet.
    public var hasUnsavedTranslation: Bool { !translations.isEmpty && saved.isEmpty }

    /// Writes `kind` beside the original under a free name (never over a file) and returns it.
    /// Throws `DocumentError.cannotWrite` when the folder does not take it: the app then asks for
    /// another place and calls `export(_:to:)`. Saving does not end the job: the other kind can still be saved.
    @discardableResult
    public func save(_ kind: DocumentOutput.Kind) throws -> URL {
        let url = try DocumentOutput.writeBeside(sourceURL, targetCode: targetCode, kind: kind, fileExtension: format.outputExtension, data: try outputData(kind))
        saved[kind] = url
        return url
    }

    /// Writes `kind` to `url`, chosen by the user in a save panel.
    public func export(_ kind: DocumentOutput.Kind, to url: URL) throws {
        let data = try outputData(kind)
        do {
            try data.write(to: url, options: [.atomic])
        } catch {
            throw DocumentError.cannotWrite(url.deletingLastPathComponent().lastPathComponent)
        }
        saved[kind] = url
    }

    /// The window is done with this document (closed, or another file chosen). A running translation
    /// stops and keeps its progress. Progress is deleted when a file was written and nothing failed;
    /// otherwise it stays (seven days) so putting the same file in again picks up where this left off.
    public func finish() {
        cancel(keepProgress: true)
        if !saved.isEmpty, failed == 0, translations.count == total { store.delete() }
    }

    private func outputData(_ kind: DocumentOutput.Kind) throws -> Data {
        if let docx { return try docx.render(translations: translations, bilingual: kind == .bilingual) }
        if let epub { return try epub.render(translations: translations, bilingual: kind == .bilingual) }
        let text = DocumentAssembler.assemble(segments, translations: translations, bilingual: kind == .bilingual)
        return Data(DocumentText.restoringLineEndings(text, crlf: usesCRLF).utf8)
    }

    private func run(with translator: TextTranslator) async {
        do {
            let outcome = try await DocumentTranslationRunner.run(
                segments: segments, translator: translator, sourceCode: sourceCode, targetCode: targetCode,
                backendIdentity: backendIdentity, store: store, maxConcurrency: maxConcurrency,
                retryDelay: retryDelay, beforeEach: beforeEach
            ) { [weak self] update in
                guard let self else { return }
                let count = update.indices.count
                if let text = update.translation {
                    for index in update.indices { self.translations[index] = text }
                    self.done += count
                    if update.fromCache { self.resumedFromSavedProgress += count }
                } else {
                    self.failed += count
                }
            }
            if outcome.stoppedEarly {
                phase = .stopped(reason: outcome.firstFailure)
                return
            }
            if outcome.translated + outcome.fromCache == 0, let reason = outcome.firstFailure {
                phase = .failed(reason)
                return
            }
            phase = .translated(failed: failed)
        } catch {
            if phase == .translating { phase = .stopped(reason: nil) }
        }
    }
}
