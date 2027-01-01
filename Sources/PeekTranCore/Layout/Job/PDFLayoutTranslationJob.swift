import CryptoKit
import Foundation
import PDFKit

/// What happened to one page.
public struct PageReport: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        /// Rebuilt with translated blocks.
        case translated
        /// Copied as it was, and why (nothing to translate, the self-check failed, a rotated page).
        case keptOriginal(String)
        /// Could not be done; the page is copied as it was and can be tried again.
        case failed(String)
        /// Not tried because the job stopped before it.
        case skipped
    }
    public var page: Int
    public var status: Status
    public var translatedBlocks = 0
    public var keptBlocks = 0
    /// Why blocks stayed English, by `LayoutKeepReason.rawValue`.
    public var keptReasons: [String: Int] = [:]
    /// The analysis and all the translations came from the saved progress: no call was made.
    public var fromCache = false
    /// What the self-check found when a page stayed original (ids and kinds only, never page text), e.g. `overlap(b23,b25)`.
    public var details: [String] = []
    /// Annotations of the page that the output has / does not have (see `LayoutPageResult`).
    public var annotationsCopied = 0
    public var annotationsDropped = 0
}

/// What the service calls cost so far. `usage` is what services reported; a call whose answer had no `usage` is counted in `calls`
/// but not in the tokens (`callsWithoutUsage`), so the total is a floor and the window says so.
public struct JobUsage: Equatable, Sendable {
    public var calls = 0
    public var promptTokens = 0
    public var completionTokens = 0
    public var callsWithoutUsage = 0
    public var totalTokens: Int { promptTokens + completionTokens }
}

public struct PDFLayoutJobOutcome: Sendable {
    public var pages: [PageReport]
    public var usage: JobUsage
    /// True when the job stopped after too many backend errors in a row; the progress is kept and `output` is nil.
    public var stoppedEarly: Bool
    /// The PDF, nil when the job stopped early.
    public var output: LayoutRenderResult?
    public var firstFailure: String?
    public var translatedPages: Int { pages.filter { $0.status == .translated }.count }
    public var failedPages: [Int] { pages.compactMap { if case .failed = $0.status { return $0.page } else { return nil } } }
}

/// Layout-preserving translation of some pages of a PDF: for each page analysis (a vision model groups the
/// lines), then translation (one batch per page), then one output PDF written by `PDFLayoutRenderer`.
///
/// Pages are independent and run with bounded concurrency. Every finished analysis and translation goes into
/// the `DocumentJobStore` as it is done, so a job that was cancelled or killed goes on where it was: the
/// pages it already did cost no calls. A page that fails keeps its original look; `maximumConsecutiveFailures`
/// backend errors in a row stop the job. Nothing here logs page text or pictures: `log` gets page numbers and counts only.
public struct PDFLayoutTranslationJob: Sendable {
    public static let maximumConsecutiveFailures = DocumentTranslationRunner.maximumConsecutiveFailures
    public static let maximumRetries = DocumentTranslationRunner.maximumRetries
    /// Version of everything that decides what a saved result means (prompts, schema of the saved analysis).
    public static var promptVersion: String { "a\(VisionPrompt.version).t\(PageTranslationPrompt.version)" }

    public struct Configuration: Sendable {
        public var sourceURL: URL
        /// File page numbers, 1-based, in the order they go in the output.
        public var pages: [Int]
        public var sourceCode: String?
        public var targetCode: String
        /// What the analysis and the translation depend on (service and model); another value means other saved results.
        public var analyzerIdentity: String
        public var translatorIdentity: String
        public var maxConcurrency = 1
        public var retryDelay: TimeInterval = 2
        /// Decision 2: unselected pages are copied into the output as they are.
        public var keepOtherPages = false
        public var renderOptions = LayoutRenderOptions()

        public init(sourceURL: URL, pages: [Int], sourceCode: String?, targetCode: String, analyzerIdentity: String, translatorIdentity: String) {
            self.sourceURL = sourceURL; self.pages = pages; self.sourceCode = sourceCode; self.targetCode = targetCode
            self.analyzerIdentity = analyzerIdentity; self.translatorIdentity = translatorIdentity
        }
    }

    public let configuration: Configuration
    private let analyzer: PageLayoutAnalyzer
    private let translator: PageBatchTranslator
    private let store: DocumentJobStore?
    private let log: (@Sendable (String) -> Void)?

    public init(configuration: Configuration, analyzer: PageLayoutAnalyzer, translator: PageBatchTranslator,
                store: DocumentJobStore?, log: (@Sendable (String) -> Void)? = nil) {
        self.configuration = configuration
        self.analyzer = analyzer
        self.translator = translator
        self.store = store
        self.log = log
    }

    // MARK: - Identity and keys

    /// The folder of a job in the `DocumentJobStore`: the same file, pages' language pair, prompts and models find the same one;
    /// another mode (reading version), prompt version or model finds another, so stale results are never reused.
    public static func storeIdentity(documentHash: String, configuration c: Configuration) -> String {
        ["layout", documentHash, c.sourceCode ?? "", c.targetCode, promptVersion, c.analyzerIdentity, c.translatorIdentity].joined(separator: "\u{1}")
    }

    func analysisKey(imageHash: String) -> String {
        DocumentJobStore.hash(["layout-analysis", Self.promptVersion, configuration.analyzerIdentity, imageHash].joined(separator: "\u{1}"))
    }

    func translationKey(_ item: PageTranslationItem) -> String {
        DocumentJobStore.hash(["layout-text", Self.promptVersion, configuration.translatorIdentity, configuration.sourceCode ?? "",
                               configuration.targetCode, item.role.rawValue, item.text].joined(separator: "\u{1}"))
    }

    // MARK: - Estimate

    /// A forecast before the job starts: two calls a page, and a tenth more for retries (design 6.2). Rough, and labelled so.
    public struct Estimate: Equatable, Sendable {
        public var pages: Int
        public var calls: Int
        public var inputTokens: Int
        public var outputTokens: Int
    }

    public static func estimate(source: URL, pages: [Int]) -> Estimate? {
        guard let document = PDFDocument(url: source) else { return nil }
        var total = Estimate(pages: 0, calls: 0, inputTokens: 0, outputTokens: 0)
        for number in pages {
            guard let page = document.page(at: number - 1) else { continue }
            let box = page.bounds(for: .cropBox)
            guard box.width > 0, box.height > 0 else { continue }
            let scale = CGFloat(PageImage.maximumLongSide) / max(box.width, box.height)
            let one = VisionCostEstimator.estimate(lines: PDFLayoutExtractor.lines(of: page),
                                                   imageWidth: Int(box.width * scale), imageHeight: Int(box.height * scale))
            total.pages += 1
            total.inputTokens += one.inputTokens
            total.outputTokens += one.outputTokens
        }
        total.calls = Int((Double(total.pages * 2) * 1.1).rounded(.up))
        return total
    }

    // MARK: - Run

    /// `onProgress` is called as each page finishes its analysis and translation (or fails), with that page's number and what the
    /// job has used so far; the output is written after the last page, so a translated page only shows as finished there.
    public func run(onPage: @escaping @Sendable (PageReport) -> Void = { _ in },
                    onProgress: @escaping @Sendable (Int, JobUsage) -> Void = { _, _ in },
                    onPageReady: @escaping @Sendable (LayoutPageInput) -> Void = { _ in }) async throws -> PDFLayoutJobOutcome {
        let c = configuration
        guard let document = PDFDocument(url: c.sourceURL) else { throw LayoutRenderError.cannotOpenSource }
        let source = PageSource(document: document)
        let tally = Tally()
        let pages = c.pages
        var results: [Int: PageResult] = [:]
        var reports: [Int: PageReport] = [:]
        var consecutiveFailures = 0
        var stopped = false
        var firstFailure: String?

        try await withThrowingTaskGroup(of: (Int, PageResult).self) { group in
            var next = 0, inFlight = 0
            func launch() {
                while !stopped, next < pages.count, inFlight < max(1, c.maxConcurrency) {
                    let number = pages[next]
                    next += 1
                    group.addTask { (number, try await self.process(page: number, source: source, tally: tally)) }
                    inFlight += 1
                }
            }
            launch()
            while let (number, result) = try await group.next() {
                inFlight -= 1
                results[number] = result
                onProgress(number, tally.snapshot)
                switch result {
                case .failed(let message, let backend):
                    if backend { consecutiveFailures += 1 }
                    if firstFailure == nil { firstFailure = message }
                    if consecutiveFailures >= Self.maximumConsecutiveFailures { stopped = true }
                    let report = PageReport(page: number, status: .failed(message))
                    reports[number] = report
                    onPage(report)
                case .ready(let input, let cached):
                    onPageReady(input)
                    consecutiveFailures = 0
                    var report = PageReport(page: number, status: .translated)
                    report.fromCache = cached
                    reports[number] = report
                case .original(let reason):
                    consecutiveFailures = 0
                    let report = PageReport(page: number, status: .keptOriginal(reason))
                    reports[number] = report
                    onPage(report)
                }
                launch()
            }
        }
        try Task.checkCancellation()

        let usage = tally.snapshot
        if stopped {
            for number in pages where reports[number] == nil {
                let report = PageReport(page: number, status: .skipped)
                reports[number] = report
                onPage(report)
            }
            log?("layout job stopped early after \(Self.maximumConsecutiveFailures) backend errors in a row")
            return PDFLayoutJobOutcome(pages: pages.compactMap { reports[$0] }, usage: usage, stoppedEarly: true, output: nil, firstFailure: firstFailure)
        }

        // Write the output: the chosen pages (or the whole document), each rebuilt or copied.
        let outputPages = c.keepOtherPages ? Array(1...document.pageCount) : pages
        let inputs: [LayoutPageInput] = outputPages.map { number in
            if case .ready(let input, _)? = results[number] { return input }
            return LayoutPageInput(pageNumber: number, box: .zero, lines: [], blocks: [], translations: [:])
        }
        let rendered = try PDFLayoutRenderer.render(source: c.sourceURL, pages: inputs, options: c.renderOptions)
        for result in rendered.pages {
            guard case .ready(_, let cached)? = results[result.pageNumber] else { continue }
            var report = PageReport(page: result.pageNumber, status: .translated)
            report.fromCache = cached
            switch result.status {
            case .translated: break
            case .original(let reason):
                report.status = .keptOriginal(Self.describe(reason))
                if case .qualityCheckFailed(let issues) = reason { report.details = issues.map(\.summary) }
            }
            report.annotationsCopied = result.annotationsCopied
            report.annotationsDropped = result.annotationsDropped
            for item in result.items {
                if item.status == .drawn { report.translatedBlocks += item.blockIDs.count } else if case .kept(let why) = item.status {
                    report.keptBlocks += item.blockIDs.count
                    report.keptReasons[why.rawValue, default: 0] += item.blockIDs.count
                }
            }
            reports[result.pageNumber] = report
            onPage(report)
        }
        log?("layout job finished: \(reports.values.filter { $0.status == .translated }.count) of \(pages.count) pages translated, \(usage.calls) calls")
        return PDFLayoutJobOutcome(pages: pages.compactMap { reports[$0] }, usage: usage, stoppedEarly: false, output: rendered, firstFailure: firstFailure)
    }

    static func describe(_ reason: LayoutPageOriginalReason) -> String {
        switch reason {
        case .nothingToTranslate: return "nothingToTranslate"
        case .qualityCheckFailed: return "qualityCheckFailed"
        case .rotatedPage: return "rotatedPage"
        case .notRequested: return "notRequested"
        }
    }

    // MARK: - One page

    enum PageResult {
        case ready(LayoutPageInput, fromCache: Bool)
        case original(String)
        /// `backend`: the service is at fault (counts towards stopping the job), not the answer's shape.
        case failed(String, backend: Bool)
    }

    private func process(page number: Int, source: PageSource, tally: Tally) async throws -> PageResult {
        try Task.checkCancellation()
        guard let loaded = await source.load(number) else { return .failed("pageUnreadable", backend: false) }
        guard !loaded.lines.isEmpty else { return .original("nothingToTranslate") }

        var allCached = true
        var blocks: [LayoutBlock]
        let imageHash = DocumentJobStore.hash(loaded.image.jpeg.base64EncodedString())
        let key = analysisKey(imageHash: imageHash)
        if let saved = store?.lookup(key), let cached = SavedAnalysis.decode(saved) {
            blocks = cached
        } else {
            allCached = false
            do {
                blocks = try await analyse(loaded, key: key, tally: tally)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as LayoutAnalysisError {
                log?("page \(number): the analysis was unusable (\(error))")
                return .failed("analysisUnusable", backend: false)
            } catch {
                log?("page \(number): the analysis call failed")
                return .failed(Self.message(error), backend: true)
            }
        }

        // What needs translating: one text per chain of blocks, keyed by the chain's first block.
        let byID = Dictionary(loaded.lines.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        blocks = LayoutPlanner.separatingChartLabels(blocks, lines: byID)
        var items: [PageTranslationItem] = []
        for chain in LayoutPlanner.chains(of: blocks, lines: byID) where !chain.contains(where: { !$0.translate }) {
            let text = chain.flatMap(\.lineIDs).compactMap { byID[$0]?.text }.joined(separator: " ")
            if DocumentSegment.hasTranslatableText(text) { items.append(PageTranslationItem(id: chain[0].id, role: chain[0].role, text: text)) }
        }
        guard !items.isEmpty else { return .original("nothingToTranslate") }

        var translations: [String: String] = [:]
        var missing: [PageTranslationItem] = []
        for item in items {
            if let saved = store?.lookup(translationKey(item)) { translations[item.id] = saved } else { missing.append(item) }
        }
        if !missing.isEmpty {
            allCached = false
            do {
                try await translate(missing, into: &translations, page: number, tally: tally)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                log?("page \(number): the translation call failed")
                return .failed(Self.message(error), backend: true)
            }
        }
        let input = LayoutPageInput(pageNumber: number, box: loaded.box, lines: loaded.lines, blocks: blocks, translations: translations)
        return .ready(input, fromCache: allCached)
    }

    /// One analysis, asked again once when the answer is not usable (bad JSON, nothing valid left).
    private func analyse(_ loaded: PageSource.Loaded, key: String, tally: Tally) async throws -> [LayoutBlock] {
        var lastError: Error = LayoutAnalysisError.noJSON
        for _ in 0..<2 {
            do {
                let analysis = try await withRetries(tally: tally) { try await analyzer.analyze(lines: loaded.lines, image: loaded.image) }
                tally.add(analysis.usage)
                store?.store(key: key, translation: SavedAnalysis.encode(analysis.blocks))
                return analysis.blocks
            } catch let error as LayoutAnalysisError {
                lastError = error
            }
        }
        throw lastError
    }

    /// A batch for the page; ids missing from the answer (or an answer that is not JSON) are asked for once more, alone. What is
    /// still missing after that stays English. Accepted translations are saved at once.
    private func translate(_ items: [PageTranslationItem], into translations: inout [String: String], page: Int, tally: Tally) async throws {
        var pending = items
        for attempt in 0..<2 where !pending.isEmpty {
            let asked = pending
            do {
                let result = try await withRetries(tally: tally) {
                    try await translator.translate(asked, sourceCode: configuration.sourceCode, targetCode: configuration.targetCode)
                }
                tally.add(result.usage)
                for item in asked {
                    guard let text = result.translations[item.id]?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
                    translations[item.id] = text
                    store?.store(key: translationKey(item), translation: text)
                }
            } catch is PageTranslationError {
                // not a usable answer: the next round asks again
            }
            pending = items.filter { translations[$0.id] == nil }
            if attempt == 0, !pending.isEmpty { log?("page \(page): \(pending.count) of \(items.count) blocks came back without a translation") }
        }
    }

    /// A service call, tried again (with a wait) when the service is busy or briefly unreachable (429, 5xx, timeout, network).
    private func withRetries<T>(tally: Tally, _ body: () async throws -> T) async throws -> T {
        var retries = 0
        while true {
            try Task.checkCancellation()
            tally.addCall()
            do {
                return try await body()
            } catch let error as TranslationError where Self.isTransient(error) && retries < Self.maximumRetries {
                retries += 1
                try await Task.sleep(nanoseconds: UInt64(configuration.retryDelay * Double(retries) * 1_000_000_000))
            }
        }
    }

    static func isTransient(_ error: TranslationError) -> Bool {
        switch error {
        case .http(let code): return code == 429 || code >= 500
        case .timeout, .network: return true
        default: return false
        }
    }

    /// A message for the page report that never holds page text (errors of the service's own wording only).
    static func message(_ error: Error) -> String {
        if let error = error as? TranslationError { return error.message }
        if error is URLError { return TranslationError.network.message }
        return "failed"
    }
}

// MARK: - Helpers

/// PDFKit is not for concurrent use: one actor reads the pages and draws their pictures.
private actor PageSource {
    struct Loaded: Sendable {
        var box: CGRect
        var lines: [LayoutLine]
        var image: PageImage
    }
    private let document: PDFDocument
    init(document: PDFDocument) { self.document = document }

    func load(_ number: Int) -> Loaded? {
        guard let page = document.page(at: number - 1), let image = PageImage.render(page) else { return nil }
        return Loaded(box: page.bounds(for: .cropBox), lines: PDFLayoutExtractor.lines(of: page), image: image)
    }
}

/// Calls and token use, added up from all pages.
private final class Tally: @unchecked Sendable {
    private let lock = NSLock()
    private var usage = JobUsage()
    func addCall() { lock.withLock { usage.calls += 1 } }
    func add(_ tokens: TokenUsage?) {
        lock.withLock {
            guard let tokens else { usage.callsWithoutUsage += 1; return }
            usage.promptTokens += tokens.promptTokens
            usage.completionTokens += tokens.completionTokens
        }
    }
    var snapshot: JobUsage { lock.withLock { usage } }
}

/// The analysis as kept in the job store (a JSON string under the analysis key).
enum SavedAnalysis {
    private struct Block: Codable {
        var id: String; var role: LayoutRole; var lines: [String]
        var bold: Bool; var serif: Bool; var translate: Bool; var continuesNext: Bool
    }

    static func encode(_ blocks: [LayoutBlock]) -> String {
        let saved = blocks.map { Block(id: $0.id, role: $0.role, lines: $0.lineIDs, bold: $0.bold, serif: $0.serif, translate: $0.translate, continuesNext: $0.continuesNext) }
        return String(decoding: (try? JSONEncoder().encode(saved)) ?? Data("[]".utf8), as: UTF8.self)
    }

    static func decode(_ text: String) -> [LayoutBlock]? {
        guard let saved = try? JSONDecoder().decode([Block].self, from: Data(text.utf8)), !saved.isEmpty else { return nil }
        return saved.map { LayoutBlock(id: $0.id, role: $0.role, lineIDs: $0.lines, bold: $0.bold, serif: $0.serif, translate: $0.translate, continuesNext: $0.continuesNext) }
    }
}
