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
    /// Characters that should have been translated and are still in the original language on this page (blocks kept for
    /// `keptReasons`, and lines the analysis put in no block, under `unassigned`).
    public var untranslatedCharacters = 0
    /// The page was rebuilt but a good part of it is still in the original language: not to be shown as translated.
    public var isPartial = false
    /// Why, mostly: a `LayoutKeepReason.rawValue` or `unassigned`.
    public var partialReason: String?

    /// A caption or a label left behind does not make a page partial; one paragraph of 120 characters, 200 characters in
    /// all, or a tenth of the page does.
    static func isPartial(missed: Int, longest: Int, total: Int) -> Bool {
        longest >= 120 || missed >= 200 || (missed >= 40 && missed * 10 >= total)
    }

    /// Counts what stayed untranslated among the blocks and the lines of a rebuilt page.
    mutating func measureCoverage(input: LayoutPageInput, items: [LayoutItem]) {
        var missed: [String: Int] = [:]
        var drawn = 0, longest = 0
        for item in items {
            switch item.status {
            case .drawn: drawn += item.source.count
            // Running heads, codes and what the analysis marked "do not translate" are meant to stay.
            case .kept(.notTranslatable): break
            case .kept(let why):
                if DocumentSegment.hasTranslatableText(item.source) {
                    missed[why.rawValue, default: 0] += item.source.count
                    longest = max(longest, item.source.count)
                }
            }
        }
        let claimed = Set(input.blocks.flatMap(\.lineIDs))
        for line in input.lines where !claimed.contains(line.id) && DocumentSegment.hasTranslatableText(line.text) {
            missed["unassigned", default: 0] += line.text.count
        }
        untranslatedCharacters = missed.values.reduce(0, +)
        isPartial = Self.isPartial(missed: untranslatedCharacters, longest: longest, total: untranslatedCharacters + drawn)
        let mainReason = missed.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
        // A page with nothing set needs its reason however little text it has.
        partialReason = isPartial || status == .keptOriginal("notSet") ? mainReason : nil
    }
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
        /// Pages an earlier run of the same job already finished (a retry): what their saved analysis has no saved
        /// translation for stays as it is, so that only failed and not yet done pages are asked for.
        public var settledPages: Set<Int> = []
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
            if report.status == .translated, case .ready(let input, _)? = results[result.pageNumber] {
                report.measureCoverage(input: input, items: result.items)
            }
            // Nothing could be set although there is text to translate: not "nothing to translate".
            if report.status == .keptOriginal("nothingToTranslate"), case .ready(let input, _)? = results[result.pageNumber] {
                report.status = .keptOriginal("notSet")
                report.measureCoverage(input: input, items: result.items)
                report.isPartial = false
                if report.untranslatedCharacters == 0 { report.status = .keptOriginal("nothingToTranslate") }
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
            } catch TranslationError.truncated {
                log?("page \(number): the analysis was cut off")
                return .failed(Self.truncatedMessage, backend: false)
            } catch {
                log?("page \(number): the analysis call failed")
                return .failed(Self.message(error), backend: true)
            }
        }
        // A retry asks nothing for a page that was already done.
        let settled = allCached && configuration.settledPages.contains(number)

        // What needs translating: one text per chain of blocks, keyed by the chain's first block.
        let byID = Dictionary(loaded.lines.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // The values of a table are not text of the block beside them: its frame would reach across both columns.
        for index in blocks.indices { blocks[index].lineIDs.removeAll { byID[$0]?.isColumnValue == true } }
        // The figures of a chart's labels stay where they are too.
        for index in blocks.indices where blocks[index].role == .chartLabel {
            blocks[index].lineIDs.removeAll { !DocumentSegment.hasTranslatableText(byID[$0]?.text ?? "") }
        }
        blocks.removeAll { $0.lineIDs.isEmpty }
        blocks = LayoutPlanner.separatingListEntries(blocks, lines: byID)
        blocks = LayoutPlanner.separatingColumns(blocks, lines: byID)
        blocks = LayoutPlanner.separatingParagraphs(blocks, lines: byID)
        blocks = LayoutPlanner.separatingChartLabels(blocks, lines: byID)
        blocks = LayoutPlanner.translatingWords(blocks, lines: byID)
        var items: [PageTranslationItem] = []
        for chain in LayoutPlanner.chains(of: blocks, lines: byID) where !chain.contains(where: { !$0.translate }) {
            let text = chain.flatMap(\.lineIDs).compactMap { byID[$0]?.text }.joined(separator: " ")
            if DocumentSegment.hasTranslatableText(text) { items.append(PageTranslationItem(id: chain[0].id, role: chain[0].role, text: text)) }
        }
        guard !items.isEmpty else { return .original("nothingToTranslate") }

        var translations: [String: String] = [:]
        var missing: [PageTranslationItem] = []
        for item in items {
            if let saved = store?.lookup(translationKey(item)), !isUntranslated(saved, item) { translations[item.id] = saved } else { missing.append(item) }
        }
        if !missing.isEmpty, !settled {
            allCached = false
            do {
                try await translate(missing, into: &translations, page: number, tally: tally)
            } catch is CancellationError {
                throw CancellationError()
            } catch TranslationError.truncated {
                log?("page \(number): the translation was cut off")
                return .failed(Self.truncatedMessage, backend: false)
            } catch {
                log?("page \(number): the translation call failed")
                return .failed(Self.message(error), backend: true)
            }
        }
        // Nothing at all came back: not a translated page, and one to try again.
        if translations.isEmpty { return .failed("translationUnusable", backend: false) }
        let input = LayoutPageInput(pageNumber: number, box: loaded.box, lines: loaded.lines, blocks: blocks, translations: translations)
        return .ready(input, fromCache: allCached)
    }

    /// A page with more lines than this is analysed in parts, and its lines without words (table numbers) are not sent.
    static let largePageLines = 250
    static let linesPerAnalysis = 150
    /// A page's texts are asked for in batches of about this many characters.
    static let charactersPerBatch = 8000
    /// How many times a batch that gives nothing usable is cut in two.
    static let maximumSplits = 3

    /// The analysis of a page; a very large one in parts, whose blocks are put together in order.
    private func analyse(_ loaded: PageSource.Loaded, key: String, tally: Tally) async throws -> [LayoutBlock] {
        var lines = loaded.lines
        if lines.count > Self.largePageLines {
            // A line with no words is never translated: left out of the question, it stays on the page as it is.
            lines = lines.filter { DocumentSegment.hasTranslatableText($0.text) }
        }
        guard !lines.isEmpty else { return [] }
        let size = lines.count > Self.largePageLines ? Self.linesPerAnalysis : lines.count
        var blocks: [LayoutBlock] = []
        for start in stride(from: 0, to: lines.count, by: size) {
            blocks += try await analyse(Array(lines[start..<min(start + size, lines.count)]), image: loaded.image, tally: tally)
        }
        for index in blocks.indices { blocks[index].id = "b\(index + 1)" }
        store?.store(key: key, translation: SavedAnalysis.encode(blocks))
        return blocks
    }

    /// One analysis, asked again once when the answer is not usable (bad JSON, nothing valid left); an answer that was
    /// cut off is asked for in two halves.
    private func analyse(_ lines: [LayoutLine], image: PageImage, tally: Tally) async throws -> [LayoutBlock] {
        var lastError: Error = LayoutAnalysisError.noJSON
        for _ in 0..<2 {
            do {
                let analysis = try await withRetries(tally: tally) { try await analyzer.analyze(lines: lines, image: image) }
                tally.add(analysis.usage)
                return analysis.blocks
            } catch let error as LayoutAnalysisError {
                lastError = error
            } catch TranslationError.truncated where lines.count > 20 {
                let half = lines.count / 2
                let first = try await analyse(Array(lines[..<half]), image: image, tally: tally)
                return try await first + analyse(Array(lines[half...]), image: image, tally: tally)
            }
        }
        throw lastError
    }

    private func isUntranslated(_ translation: String, _ item: PageTranslationItem) -> Bool {
        PageTranslationCheck.isUntranslated(translation, source: item.text, sourceCode: configuration.sourceCode, targetCode: configuration.targetCode)
    }

    /// The page's texts, batch by batch. Accepted translations are saved at once; what is still missing after the
    /// repeats stays in the original language. Throws `truncated` only when that left nothing at all.
    private func translate(_ items: [PageTranslationItem], into translations: inout [String: String], page: Int, tally: Tally) async throws {
        var batches: [[PageTranslationItem]] = []
        var size = 0
        for item in items {
            if batches.isEmpty || size + item.text.count > Self.charactersPerBatch {
                batches.append([])
                size = 0
            }
            batches[batches.count - 1].append(item)
            size += item.text.count
        }
        var cutOff = false
        for batch in batches {
            try await translate(batch: batch, depth: 0, into: &translations, cutOff: &cutOff, tally: tally)
        }
        let missing = items.filter { translations[$0.id] == nil }.count
        if missing > 0 { log?("page \(page): \(missing) of \(items.count) blocks came back without a translation") }
        if cutOff, translations.isEmpty { throw TranslationError.truncated }
    }

    /// One batch. Ids missing from the answer are asked for once more, alone; an answer with nothing usable (not JSON,
    /// cut off) is asked for again in two halves, so that one awkward text does not lose the whole page.
    private func translate(batch: [PageTranslationItem], depth: Int, into translations: inout [String: String],
                           cutOff: inout Bool, tally: Tally) async throws {
        do {
            let result = try await withRetries(tally: tally) {
                try await translator.translate(batch, sourceCode: configuration.sourceCode, targetCode: configuration.targetCode)
            }
            tally.add(result.usage)
            let answers = result.translations.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            for item in batch {
                guard let text = answers[item.id], !text.isEmpty, !isUntranslated(text, item) else { continue }
                // Run on into a neighbour: asked for once more, on its own; the second answer is taken as it comes.
                if depth == 0, PageTranslationCheck.repeatsAnother(item, in: batch, translations: answers) { continue }
                translations[item.id] = text
                store?.store(key: translationKey(item), translation: text)
            }
        } catch is PageTranslationError {
            // not a usable answer: asked again below
        } catch TranslationError.truncated {
            cutOff = true
        }
        let pending = batch.filter { translations[$0.id] == nil }
        guard !pending.isEmpty else { return }
        if pending.count == batch.count, batch.count > 1, depth < Self.maximumSplits {
            let half = batch.count / 2
            for part in [Array(batch[..<half]), Array(batch[half...])] {
                try await translate(batch: part, depth: depth + 1, into: &translations, cutOff: &cutOff, tally: tally)
            }
        } else if depth == 0 {
            try await translate(batch: pending, depth: 1, into: &translations, cutOff: &cutOff, tally: tally)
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

    static var truncatedMessage: String {
        String(localized: "The answer was cut off at the output limit: the page has too much text, or the model spends the limit on reasoning")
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
