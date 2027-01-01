import Combine
import Foundation

/// One document being translated: reads and parses the file, runs
/// `DocumentTranslationRunner`, keeps progress in a `DocumentJobStore`, writes
/// the result beside the original. The window observes it.
@MainActor
public final class DocumentTranslationJob: ObservableObject {
    public static let maximumBytes = 10 * 1024 * 1024

    public enum Phase: Equatable {
        case idle
        case translating
        /// Done; every segment translated.
        case completed(output: URL)
        /// Written, but some segments failed and keep their original text.
        case completedWithFailures(output: URL, failed: Int)
        /// The run stopped before the end (backend failing, or the user stopped it).
        case stopped(reason: String?)
        case failed(String)
        /// The translation is ready but the folder beside the original does not take the file:
        /// the app asks where to save it (`export(to:)`).
        case needsSaveLocation(folder: String)
    }

    public let sourceURL: URL
    public let format: DocumentFormat
    public private(set) var segments: [DocumentSegment] = []
    @Published public private(set) var phase: Phase = .idle
    /// Translatable segments finished (translated, or found in saved progress) / all of them.
    @Published public private(set) var done = 0
    @Published public private(set) var failed = 0
    @Published public private(set) var resumedFromSavedProgress = 0
    /// A file holding a stopped run's translation so far.
    @Published public private(set) var partialOutput: URL?
    public private(set) var total = 0
    public let sourceCode: String?
    public let targetCode: String
    public var bilingual: Bool

    private var translations: [Int: String] = [:]
    private var usesCRLF = false
    private var docx: DocxPackage?
    private let store: DocumentJobStore
    private let provider: TextTranslatorProvider
    private let backendIdentity: String
    private let maxConcurrency: Int
    private var outputURL: URL?
    private var task: Task<Void, Never>?
    private let beforeEach: (@Sendable () async -> Void)?
    private let retryDelay: TimeInterval

    /// Reads and parses `sourceURL`; throws `DocumentError` when it cannot be translated.
    public init(
        sourceURL: URL, provider: TextTranslatorProvider, languages: LanguagePreferences,
        targetOverrideCode: String? = nil, backendIdentity: String, maxConcurrency: Int,
        bilingual: Bool = false, storeRoot: URL = DocumentJobStore.defaultRoot,
        retryDelay: TimeInterval = 2, beforeEach: (@Sendable () async -> Void)? = nil
    ) throws {
        guard let format = DocumentFormat(fileExtension: sourceURL.pathExtension) else {
            throw DocumentError.unsupportedFormat(sourceURL.pathExtension)
        }
        self.sourceURL = sourceURL
        self.format = format
        self.provider = provider
        self.backendIdentity = backendIdentity
        self.maxConcurrency = maxConcurrency
        self.bilingual = bilingual
        self.beforeEach = beforeEach
        self.retryDelay = retryDelay

        let identityText: String
        if format == .docx {
            let package = try DocxPackage.open(sourceURL)
            docx = package
            segments = package.segments
            identityText = segments.map(\.body).joined(separator: "\u{1}")
        } else {
            let size = (try? sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size > Self.maximumBytes { throw DocumentError.tooLarge(Self.maximumBytes / 1024 / 1024) }
            guard let raw = (try? String(contentsOf: sourceURL, encoding: .utf8))
                ?? (try? String(contentsOf: sourceURL, encoding: .utf16)) else { throw DocumentError.unreadable }
            if raw.unicodeScalars.contains(where: { $0.value == 0 }) { throw DocumentError.unreadable }
            let normalized = DocumentText.normalized(raw.hasPrefix("\u{FEFF}") ? String(raw.dropFirst()) : raw)
            guard !normalized.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw DocumentError.empty }
            usesCRLF = normalized.usesCRLF
            segments = DocumentParser.parse(normalized.text, format: format)
            identityText = normalized.text
        }
        total = segments.filter(\.isTranslatable).count
        guard total > 0 else { throw DocumentError.nothingToTranslate }

        // One verdict for the whole document, from its own text: a mixed
        // document must not flip direction paragraph by paragraph.
        let sample = String(segments.filter(\.isTranslatable).map(\.body).joined(separator: "\n").prefix(4000))
        let detected = SelectionLanguageDirection.detectLanguageCode(
            of: sample, myLanguageCode: languages.myLanguageCode, foreignLanguageCode: languages.foreignLanguageCode)
        sourceCode = detected
        targetCode = targetOverrideCode ?? SelectionLanguageDirection.targetCode(
            forDetected: detected, myLanguageCode: languages.myLanguageCode, foreignLanguageCode: languages.foreignLanguageCode)
        if let detected, SelectionLanguageDirection.isSameLanguage(detected, targetCode) { throw DocumentError.sameLanguage }
        store = DocumentJobStore(
            root: storeRoot,
            identity: [DocumentJobStore.hash(identityText), sourceCode ?? "", targetCode, backendIdentity].joined(separator: "\u{1}"),
            sourceName: sourceURL.lastPathComponent)
    }

    /// Word files have no bilingual layout (a translation cannot be put next to the paragraph without
    /// moving the page layout), so the choice is ignored for them.
    public var supportsBilingual: Bool { format != .docx }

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
        translations = [:]
        done = 0
        failed = 0
        resumedFromSavedProgress = 0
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

    /// Writes the translation (what exists so far) to `url`, for when the folder beside the original is not writable.
    public func export(to url: URL) throws {
        let data = try outputData()
        do {
            try data.write(to: url, options: [.atomic])
        } catch {
            throw DocumentError.cannotWrite(url.deletingLastPathComponent().lastPathComponent)
        }
        outputURL = url
        if case .stopped = phase {
            partialOutput = url
        } else {
            finishIfComplete(output: url)
        }
    }

    /// For a stopped run: writes what is translated so far (the rest in the
    /// original text) beside the original, or over the file this job already
    /// wrote. Continuing later rewrites the same file. Throws
    /// `DocumentError.cannotWrite`; the app then offers a save panel.
    public func savePartial() throws {
        if let existing = outputURL {
            try export(to: existing)
        } else {
            let url = try DocumentOutput.writeBeside(sourceURL, targetCode: targetCode, data: try outputData())
            outputURL = url
            partialOutput = url
        }
    }

    /// The output text is exported only once; a failed segment stays in the saved progress.
    private func finishIfComplete(output: URL) {
        if failed == 0 {
            store.delete()
            phase = .completed(output: output)
        } else {
            phase = .completedWithFailures(output: output, failed: failed)
        }
    }

    private func outputData() throws -> Data {
        if let docx { return try docx.render(translations: translations) }
        let text = DocumentAssembler.assemble(segments, translations: translations, bilingual: bilingual)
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
            let data: Data
            do { data = try outputData() } catch {
                phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                return
            }
            do {
                let url: URL
                if let existing = outputURL {
                    // A retry of failed segments rewrites the file this job made.
                    try data.write(to: existing, options: [.atomic])
                    url = existing
                } else {
                    url = try DocumentOutput.writeBeside(sourceURL, targetCode: targetCode, data: data)
                }
                outputURL = url
                finishIfComplete(output: url)
            } catch {
                phase = .needsSaveLocation(folder: sourceURL.deletingLastPathComponent().lastPathComponent)
            }
        } catch {
            if phase == .translating { phase = .stopped(reason: nil) }
        }
    }

    /// Where the output was written, once it was.
    public var writtenURL: URL? { outputURL }
}
