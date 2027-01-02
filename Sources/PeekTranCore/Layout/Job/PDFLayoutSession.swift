import Combine
import CryptoKit
import Foundation
import PDFKit

/// One layout-preserving PDF translation as the window sees it: the page box, the estimate, the run with a state for every
/// page, the saved file. The pipeline itself is `PDFLayoutTranslationJob`; this only drives it and keeps what the window shows.
@MainActor
public final class PDFLayoutSession: ObservableObject {
    public enum Phase: Equatable, Sendable {
        case idle
        case running
        case finished
        /// Stopped by the user (nil) or by the job after too many service errors in a row (its first message).
        case stopped(String?)
        case failed(String)
    }

    public enum PageState: Equatable, Sendable {
        case waiting
        case working
        /// Analysed and translated; the page is written when all pages are.
        case ready
        case translated
        /// Rebuilt, but a good part is still in the original language, and why (see `PageReport.partialReason`).
        case partial(String)
        case keptOriginal(String)
        case failed(String)
    }

    public let sourceURL: URL
    public let pageCount: Int
    public var targetCode: String
    public var sourceCode: String?

    @Published public var rangeText = "" { didSet { if rangeText != oldValue { refreshSelection() } } }
    @Published public var keepOtherPages = false
    @Published public private(set) var selection: PageSelection?
    @Published public private(set) var rangeError: String?
    @Published public private(set) var estimate: PDFLayoutTranslationJob.Estimate?
    @Published public private(set) var phase: Phase = .idle
    @Published public private(set) var pageStates: [Int: PageState] = [:]
    @Published public private(set) var reports: [Int: PageReport] = [:]
    @Published public private(set) var usage = JobUsage()
    @Published public private(set) var startedAt: Date?
    @Published public private(set) var finishedAt: Date?
    @Published public private(set) var output: Data?
    @Published public private(set) var savedURL: URL?
    @Published public private(set) var saveError: String?
    /// Pages the job finished (ready, kept original or failed) in this run, for the time left.
    @Published public private(set) var completedInRun = 0

    public typealias JobFactory = @MainActor (PDFLayoutTranslationJob.Configuration, _ pagesText: String) -> PDFLayoutTranslationJob?

    /// A translated page as a one-page PDF, as soon as its page is done (for the side-by-side view), and what a page that was not
    /// translated turned out to be. Both are cleared when a run starts.
    @Published public private(set) var previews: [Int: Data] = [:]
    @Published public private(set) var previewVerdicts: [Int: CompareStatus] = [:]
    /// Goes up whenever a page's preview or state changes: the side-by-side view follows it.
    @Published public private(set) var compareRevision = 0
    private var previewChain: Task<Void, Never>?
    /// The original's page behind each page of `output`, noted on the saved file for a later side-by-side view.
    private var outputSourcePages: [Int] = []
    private var runID = 0

    private let makeJob: JobFactory
    private let concurrency: Int
    private let analyzerIdentity: String
    private let translatorIdentity: String
    private var task: Task<Void, Never>?
    private var estimateTask: Task<Void, Never>?
    private var pageTimes: [Date] = []

    public init(sourceURL: URL, pageCount: Int, targetCode: String, sourceCode: String? = nil, concurrency: Int,
                analyzerIdentity: String, translatorIdentity: String, makeJob: @escaping JobFactory) {
        self.sourceURL = sourceURL; self.pageCount = pageCount; self.targetCode = targetCode; self.sourceCode = sourceCode
        self.concurrency = max(1, concurrency)
        self.analyzerIdentity = analyzerIdentity; self.translatorIdentity = translatorIdentity
        self.makeJob = makeJob
        // All pages, until the user types a range.
        rangeText = pageCount > 0 ? (pageCount == 1 ? "1" : "1-\(pageCount)") : ""
        refreshSelection()
    }

    public var isRunning: Bool { phase == .running }
    public var canStart: Bool { selection != nil && !isRunning }
    /// What is translated but not saved: the window asks before it is lost.
    public var hasUnsavedOutput: Bool { output != nil && savedURL == nil }
    public var failedPages: [Int] { pageStates.compactMap { if case .failed = $0.value { return $0.key } else { return nil } }.sorted() }
    public var canRetry: Bool {
        guard !isRunning else { return false }
        switch phase {
        case .stopped, .failed: return selection != nil
        case .finished: return !failedPages.isEmpty
        case .idle, .running: return false
        }
    }
    public var needsLargeJobConfirmation: Bool { selection?.needsConfirmation ?? false }

    // MARK: - The page box and the estimate

    private func refreshSelection() {
        estimateTask?.cancel()
        do {
            let parsed = try PageSelection.parse(rangeText, pageCount: pageCount)
            selection = parsed
            rangeError = nil
            let url = sourceURL
            estimateTask = Task { [weak self] in
                let value = await Task.detached(priority: .userInitiated) { PDFLayoutTranslationJob.estimate(source: url, pages: parsed.pages) }.value
                guard !Task.isCancelled else { return }
                self?.estimate = value
            }
        } catch let error as PageRangeError {
            selection = nil
            estimate = nil
            rangeError = PageRangeMessage.text(for: error)
        } catch {
            selection = nil
            estimate = nil
        }
    }

    /// Seconds for the whole selection before the run; while it runs, the time left from the pages done so far.
    public func secondsRemaining(now: Date = Date()) -> Double? {
        guard let selection else { return nil }
        let total = selection.count
        guard isRunning, let startedAt else {
            return LayoutTimeEstimate.seconds(pages: total, concurrency: concurrency)
        }
        let done = min(completedInRun, total)
        let elapsed = now.timeIntervalSince(startedAt)
        let perPage = done >= 2 ? elapsed * Double(max(1, concurrency)) / Double(done) : nil
        return LayoutTimeEstimate.seconds(pages: total - done, concurrency: concurrency, measuredSecondsPerPage: perPage)
    }

    // MARK: - Run

    public func start() { start(settled: []) }

    private func start(settled: Set<Int>) {
        guard canStart, let selection else { return }
        var configuration = PDFLayoutTranslationJob.Configuration(
            sourceURL: sourceURL, pages: selection.pages, sourceCode: sourceCode, targetCode: targetCode,
            analyzerIdentity: analyzerIdentity, translatorIdentity: translatorIdentity)
        configuration.maxConcurrency = concurrency
        configuration.keepOtherPages = keepOtherPages
        configuration.settledPages = settled
        guard let job = makeJob(configuration, rangeText) else {
            phase = .failed(String(localized: "The translation service is not set up."))
            return
        }
        // A finished page's work is saved: running it again costs no call.
        pageStates = Dictionary(uniqueKeysWithValues: selection.pages.map { ($0, PageState.waiting) })
        reports = [:]
        usage = JobUsage()
        output = nil; savedURL = nil; saveError = nil
        previews = [:]; previewVerdicts = [:]
        runID += 1
        let thisRun = runID
        previewChain = nil
        compareRevision += 1
        completedInRun = 0
        startedAt = Date(); finishedAt = nil
        phase = .running
        for page in selection.pages.prefix(max(1, concurrency)) { pageStates[page] = .working }

        task = Task { [weak self] in
            do {
                let outcome = try await job.run(
                    onPage: { report in Task { @MainActor [weak self] in self?.received(report) } },
                    onProgress: { page, used in Task { @MainActor [weak self] in self?.progressed(page: page, usage: used) } },
                    onPageReady: { input in Task { @MainActor [weak self] in self?.queuePreview(input, configuration: configuration, run: thisRun) } })
                await MainActor.run { [weak self] in self?.finish(outcome) }
            } catch is CancellationError {
                await MainActor.run { [weak self] in self?.stopped(nil) }
            } catch {
                await MainActor.run { [weak self] in self?.phase = .failed((error as? LocalizedError)?.errorDescription ?? String(localized: "The PDF could not be translated.")); self?.finishedAt = Date() }
            }
        }
    }

    public func stop() {
        task?.cancel()
    }

    /// Everything done is saved by the job; running the same pages again only does what is missing.
    public func retry() {
        guard canRetry else { return }
        let done = pageStates.filter {
            switch $0.value {
            case .ready, .translated, .partial, .keptOriginal: return true
            case .waiting, .working, .failed: return false
            }
        }
        phase = .idle
        start(settled: Set(done.keys))
    }

    /// Ends the session (window closed): a run stops, its progress stays on disk.
    public func close() {
        task?.cancel()
        estimateTask?.cancel()
    }

    // MARK: - Side-by-side view

    /// What the right side shows for a page now.
    public func compareStatus(page: Int) -> CompareStatus {
        if let verdict = previewVerdicts[page] {
            // The preview is judged page by page; only the finished output knows that a translated page is partly in English.
            if verdict == .translated, case .partial(let why)? = pageStates[page] { return .partial(why) }
            return verdict
        }
        switch pageStates[page] ?? .waiting {
        case .waiting: return .waiting
        case .working, .ready: return .working
        case .translated: return previews[page] != nil ? .translated : .working
        case .partial(let why): return previews[page] != nil ? .partial(why) : .working
        case .keptOriginal(let why): return .keptOriginal(why)
        case .failed(let message): return .failed(message)
        }
    }

    public func compareStatuses() -> [Int: CompareStatus] {
        Dictionary(uniqueKeysWithValues: (selection?.pages ?? []).map { ($0, compareStatus(page: $0)) })
    }

    /// The original's chosen pages and a right side that follows the run (`update` it on `compareRevision`).
    public func makeCompareDocuments() -> PDFCompareDocuments? {
        guard let pages = selection?.pages else { return nil }
        let documents = PDFCompareDocuments(source: sourceURL, pages: pages)
        documents?.update(statuses: compareStatuses(), translated: previews)
        return documents
    }

    /// One page is written on its own, one after another, as soon as its analysis and translation are in.
    private func queuePreview(_ input: LayoutPageInput, configuration: PDFLayoutTranslationJob.Configuration, run: Int) {
        let previous = previewChain
        previewChain = Task { [weak self] in
            await previous?.value
            guard let self, self.runID == run, !Task.isCancelled else { return }
            var options = configuration.renderOptions
            options.keepAnnotations = false
            let url = configuration.sourceURL
            let result = await Task.detached(priority: .userInitiated) { try? PDFLayoutRenderer.render(source: url, pages: [input], options: options) }.value
            guard self.runID == run, let result, let page = result.pages.first else { return }
            switch page.status {
            case .translated:
                self.previews[input.pageNumber] = result.data
                self.previewVerdicts[input.pageNumber] = .translated
            case .original(let reason):
                self.previewVerdicts[input.pageNumber] = .keptOriginal(PDFLayoutTranslationJob.describe(reason))
            }
            self.compareRevision += 1
        }
    }

    /// After the last page: a translated page that has no preview (its picture failed) is taken from the finished output.
    private func fillPreviewsFromOutput() {
        guard let output, let document = PDFDocument(data: output), let pages = selection?.pages else { return }
        for (index, number) in pages.enumerated() where previews[number] == nil && pageStates[number] == .translated {
            let at = keepOtherPages ? number - 1 : index
            guard let page = document.page(at: at), let copy = page.copy() as? PDFPage else { continue }
            let single = PDFDocument()
            single.insert(copy, at: 0)
            if let data = single.dataRepresentation() { previews[number] = data; previewVerdicts[number] = .translated }
        }
    }

    private func progressed(page: Int, usage used: JobUsage) {
        guard phase == .running else { return }
        compareRevision += 1
        usage = used
        completedInRun += 1
        if case .failed = pageStates[page] { return }
        if pageStates[page] == .waiting || pageStates[page] == .working { pageStates[page] = .ready }
        // the next page not yet started is now being worked on
        if let next = pageStates.filter({ $0.value == .waiting }).keys.min() { pageStates[next] = .working }
    }

    private func received(_ report: PageReport) {
        compareRevision += 1
        reports[report.page] = report
        switch report.status {
        case .failed(let message): pageStates[report.page] = .failed(message)
        case .keptOriginal(let why): pageStates[report.page] = .keptOriginal(why)
        case .skipped: pageStates[report.page] = .waiting
        case .translated: pageStates[report.page] = report.isPartial ? .partial(report.partialReason ?? "") : .translated
        }
    }

    private func finish(_ outcome: PDFLayoutJobOutcome) {
        usage = outcome.usage
        for report in outcome.pages { received(report) }
        output = outcome.output?.data
        outputSourcePages = outcome.output?.pages.map(\.pageNumber) ?? []
        fillPreviewsFromOutput()
        compareRevision += 1
        finishedAt = Date()
        if outcome.stoppedEarly {
            phase = .stopped(outcome.firstFailure)
        } else {
            phase = .finished
        }
    }

    private func stopped(_ reason: String?) {
        phase = .stopped(reason)
        finishedAt = Date()
        // pages that were only "working" go back to waiting
        for (page, state) in pageStates where state == .working { pageStates[page] = .waiting }
    }

    // MARK: - Identity

    nonisolated static let hashChunkBytes = 1 << 20

    /// What names the saved progress: the file's content, so a changed PDF never picks up old work.
    public nonisolated static func documentHash(of url: URL) -> String {
        // Read piece by piece: a PDF may be larger than what should be in memory at once.
        guard let handle = try? FileHandle(forReadingFrom: url) else { return DocumentJobStore.hash(url.path) }
        defer { try? handle.close() }
        var hasher = SHA256()
        do {
            while try autoreleasepool(invoking: {
                guard let chunk = try handle.read(upToCount: hashChunkBytes), !chunk.isEmpty else { return false }
                hasher.update(data: chunk)
                return true
            }) {}
        } catch {
            return DocumentJobStore.hash(url.path)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The same PDF is put in again with the same settings: the progress folder of a finished save is removed by the window.
    public static func makeStore(configuration c: PDFLayoutTranslationJob.Configuration, pagesText: String, backendIdentity: String,
                                 root: URL = DocumentJobStore.defaultRoot) -> DocumentJobStore {
        DocumentJobStore(
            root: root,
            identity: PDFLayoutTranslationJob.storeIdentity(documentHash: documentHash(of: c.sourceURL), configuration: c),
            sourceName: c.sourceURL.lastPathComponent,
            details: .init(sourcePath: c.sourceURL.path, sourceCode: c.sourceCode, targetCode: c.targetCode, backendIdentity: backendIdentity,
                           mode: "layout", pages: pagesText))
    }

    // MARK: - Save

    /// The PDF beside the original (`name.zh-Hans.pdf`), never over a file. Throws `DocumentError.cannotWrite` when the folder does not take it.
    @discardableResult
    public func save() throws -> URL {
        guard let output else { throw DocumentError.cannotWrite(sourceURL.deletingLastPathComponent().lastPathComponent) }
        let url = try DocumentOutput.writeBeside(sourceURL, targetCode: targetCode, fileExtension: "pdf", data: output)
        mark(url)
        savedURL = url
        return url
    }

    private func mark(_ url: URL) {
        SourcePagesMark(sourcePageCount: pageCount, pages: outputSourcePages).write(to: url)
    }

    public func export(to url: URL) throws {
        guard let output else { return }
        try output.write(to: url, options: [.atomic])
        mark(url)
        savedURL = url
    }
}
