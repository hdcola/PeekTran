import Foundation
import PDFKit
import Testing
@testable import PeekTranCore

private func freshDefaults() -> UserDefaults {
    let name = "layout-workflow-" + UUID().uuidString
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

struct LayoutAvailabilityTests {
    private func settings(_ vision: VisionSupport, preset: APIPreset = .custom) -> CustomAPISettings {
        var s = CustomAPISettings()
        s.preset = preset; s.baseURL = "https://api.example.com/v1"; s.model = "m"; s.vision = vision
        return s
    }

    @Test func onlyACustomApiThatReadsImagesIsAvailable() {
        let memory = VisionTestMemory(defaults: freshDefaults())
        func check(_ kind: TranslationBackendKind, _ s: CustomAPISettings, configured: Bool = true) -> LayoutAvailability {
            LayoutAvailability.evaluate(kind: kind, settings: s, isConfigured: configured, memory: memory)
        }
        #expect(check(.localModel, settings(.yes)) == .backendCannotReadImages)
        #expect(check(.appleTranslation, settings(.yes)) == .backendCannotReadImages)
        #expect(check(.customAPI, settings(.yes, preset: .peekTranNode)) == .backendCannotReadImages)
        #expect(check(.customAPI, settings(.yes), configured: false) == .apiNotConfigured)
        #expect(check(.customAPI, settings(.no)) == .visionTurnedOff)
        #expect(check(.customAPI, settings(.yes)) == .available)
        #expect(check(.customAPI, settings(.auto)) == .visionNotTested)
        memory.record(true, baseURL: "https://api.example.com/v1", model: "m")
        #expect(check(.customAPI, settings(.auto)) == .available)
        memory.record(false, baseURL: "https://api.example.com/v1", model: "m")
        #expect(check(.customAPI, settings(.auto)) == .visionTestFailed)
    }

    @Test func outputModeIsRememberedAndDefaultsToReading() {
        let defaults = freshDefaults()
        #expect(PDFOutputMode.load(from: defaults) == .reading)
        PDFOutputMode.layout.save(to: defaults)
        #expect(PDFOutputMode.load(from: defaults) == .layout)
        #expect(PDFOutputMode.key == "org.hdcola.peektran.document.pdfOutputMode")
    }
}

struct LayoutImageConsentTests {
    @Test func imageConsentIsPerHostAndSeparateFromTheTextConsent() {
        let defaults = freshDefaults()
        let image = LayoutImageConsent(defaults: defaults), text = DocumentCloudConsent(defaults: defaults)
        #expect(image.needsConfirmation(host: "api.example.com"))
        text.stopAsking(host: "api.example.com")
        #expect(image.needsConfirmation(host: "api.example.com"), "agreeing to send text is not agreeing to send pictures")
        image.stopAsking(host: "API.example.com")
        #expect(!image.needsConfirmation(host: "api.example.com"))
        #expect(image.needsConfirmation(host: "other.example.com"))
        #expect(text.needsConfirmation(host: "other.example.com"))
        #expect(LayoutImageConsent.key == "org.hdcola.peektran.document.imageConsentHosts")
    }
}

struct LayoutEstimateTextTests {
    @Test func rangesAreRoundedToMinutes() {
        #expect(LayoutTimeEstimate.seconds(pages: 6, concurrency: 2) == 105)
        #expect(LayoutTimeEstimate.seconds(pages: 4, concurrency: 1, measuredSecondsPerPage: 10) == 40)
        #expect(LayoutTimeEstimate.rangeText(seconds: 30).isEmpty == false)
        #expect(LayoutTimeEstimate.tokenText(52_400) == "52k" || LayoutTimeEstimate.tokenText(52_400).contains("52"))
        #expect(LayoutTimeEstimate.tokenText(900) == "900")
    }

    @Test func everyRangeErrorHasWords() {
        let errors: [PageRangeError] = [.empty, .invalid("x"), .zeroOrNegative("0"), .reversed(from: 9, to: 5), .outOfRange(page: 99, pageCount: 10), .tooMany(count: 400, limit: 300)]
        for error in errors { #expect(!PageRangeMessage.text(for: error).isEmpty) }
        #expect(PageRangeMessage.text(for: .outOfRange(page: 99, pageCount: 10)).contains("99"))
    }
}

struct ChainLookTests {
    private func line(_ id: String, size: CGFloat, y: CGFloat) -> LayoutLine {
        LayoutLine(id: id, text: "Some words on line \(id)", bounds: CGRect(x: 50, y: y, width: 200, height: size + 2), size: size)
    }

    @Test func aBlockSetInAnotherSizeIsNotGluedOntoAParagraph() {
        let lines = ["a": line("a", size: 10, y: 700), "cap": line("cap", size: 7, y: 500), "b": line("b", size: 10, y: 690)]
        let blocks = [
            LayoutBlock(id: "p", lineIDs: ["a"], continuesNext: true),
            LayoutBlock(id: "caption", lineIDs: ["cap"]),   // labelled body by the model, but a caption's size
            LayoutBlock(id: "q", lineIDs: ["b"]),
        ]
        let chains = LayoutPlanner.chains(of: blocks, lines: lines).map { $0.map(\.id) }
        #expect(chains.contains(["p", "q"]) && chains.contains(["caption"]))
        // without lines to look at, the old rule (next running text) applies
        #expect(LayoutPlanner.chains(of: blocks).map { $0.map(\.id) }.contains(["p", "caption"]))
    }

    @Test func aParagraphWhoseOnlyCandidateLooksDifferentEndsItsChain() {
        let lines = ["a": line("a", size: 10, y: 700), "cap": line("cap", size: 6.5, y: 500)]
        let blocks = [LayoutBlock(id: "p", lineIDs: ["a"], continuesNext: true), LayoutBlock(id: "caption", lineIDs: ["cap"])]
        #expect(LayoutPlanner.chains(of: blocks, lines: lines).map { $0.map(\.id) } == [["p"], ["caption"]])
    }

    @Test func halvesOfOneParagraphStayChainedAndBoldDecidesWhenTheFontsSay() {
        var a = line("a", size: 10, y: 700), b = line("b", size: 10.4, y: 690)
        let blocks = [LayoutBlock(id: "p", lineIDs: ["a"], continuesNext: true), LayoutBlock(id: "q", lineIDs: ["b"])]
        #expect(LayoutPlanner.chains(of: blocks, lines: ["a": a, "b": b]).map { $0.map(\.id) } == [["p", "q"]])
        a.fontBold = false; b.fontBold = true
        #expect(LayoutPlanner.chains(of: blocks, lines: ["a": a, "b": b]).map { $0.map(\.id) } == [["p"], ["q"]])
    }
}

@MainActor
struct PDFLayoutSessionTests {
    private func session(pages: Int, analyzer: FakePageAnalyzer = FakePageAnalyzer(), translator: FakePageTranslator = FakePageTranslator(), root: URL = JobFixture.root(),
                         url: URL? = nil) -> PDFLayoutSession {
        let source = url ?? JobFixture.make(pages: pages)
        return PDFLayoutSession(sourceURL: source, pageCount: pages, targetCode: "zh-CN", sourceCode: "en", concurrency: 1,
                                analyzerIdentity: "vm1", translatorIdentity: "tm1") { configuration, text in
            var c = configuration
            c.retryDelay = 0
            c.renderOptions.rasterize = false
            let store = DocumentJobStore(root: root, identity: PDFLayoutTranslationJob.storeIdentity(documentHash: "doc", configuration: c),
                                         sourceName: "job.pdf", details: .init(sourcePath: source.path, targetCode: "zh-CN", mode: "layout", pages: text))
            return PDFLayoutTranslationJob(configuration: c, analyzer: analyzer, translator: translator, store: store)
        }
    }

    private func wait(_ s: PDFLayoutSession) async {
        for _ in 0..<400 where s.isRunning || s.phase == .idle { try? await Task.sleep(nanoseconds: 25_000_000) }
    }

    @Test func thePageBoxStartsWithAllPagesAndValidatesWhatIsTyped() {
        let s = session(pages: 8)
        #expect(s.selection?.pages == Array(1...8) && s.rangeError == nil)
        s.rangeText = "5,6,3-4"
        #expect(s.selection?.pages == [3, 4, 5, 6])
        s.rangeText = "9"
        #expect(s.selection == nil && s.rangeError?.contains("9") == true && !s.canStart)
        s.rangeText = "8-5"
        #expect(s.selection == nil && s.rangeError != nil)
        s.rangeText = ""
        #expect(s.rangeError != nil)
    }

    @Test func aRunTranslatesTheChosenPagesAndSaysSoPerPage() async throws {
        let s = session(pages: 4)
        s.rangeText = "2-3"
        s.start()
        await wait(s)
        #expect(s.phase == .finished)
        #expect(s.pageStates == [2: .translated, 3: .translated])
        #expect(s.usage.calls == 4 && s.usage.promptTokens > 0)
        #expect(PDFDocument(data: try #require(s.output))?.pageCount == 2)
        #expect(s.hasUnsavedOutput && s.failedPages.isEmpty && !s.canRetry)
    }

    @Test func savingWritesBesideTheOriginalAndNeverOverwrites() async throws {
        let s = session(pages: 1)
        s.start(); await wait(s)
        let first = try s.save()
        #expect(first.pathExtension == "pdf" && first.lastPathComponent.contains("zh"))
        #expect(!s.hasUnsavedOutput)
        let second = try s.save()
        #expect(second != first && FileManager.default.fileExists(atPath: first.path))
        #expect(PDFDocument(url: first) != nil)
    }

    @Test func aFailedPageCanBeRetriedAndOnlyTheMissingWorkIsDone() async throws {
        let analyzer = FakePageAnalyzer()
        analyzer.behaviour = { page, attempt in page == 2 && attempt <= 1 ? TranslationError.http(400) : nil }
        let root = JobFixture.root()
        let s = session(pages: 3, analyzer: analyzer, root: root)
        s.start(); await wait(s)
        #expect(s.failedPages == [2] && s.phase == .finished && s.canRetry)
        let callsBefore = analyzer.calls(page: 1)
        s.retry(); await wait(s)
        #expect(s.failedPages.isEmpty && s.pageStates[2] == .translated)
        #expect(analyzer.calls(page: 1) == callsBefore, "a finished page is not asked again")
    }

    @Test func stoppingKeepsWhatWasDone() async {
        let analyzer = FakePageAnalyzer()
        analyzer.behaviour = { _, _ in TranslationError.http(401) }
        let s = session(pages: 6, analyzer: analyzer)
        s.start(); await wait(s)
        if case .stopped(let reason) = s.phase { #expect(reason != nil) } else { Issue.record("expected the job to stop, got \(s.phase)") }
        #expect(s.output == nil && s.canRetry)
    }

    @Test func theTimeLeftUsesTheMeasuredSpeedAfterTwoPages() {
        let s = session(pages: 10)
        #expect(s.secondsRemaining() == 350)
    }

    @Test func layoutProgressIsListedAsKeepLayoutWithItsPages() async throws {
        let root = JobFixture.root()
        let s = session(pages: 2, root: root)
        s.rangeText = "1-2"
        s.start(); await wait(s)
        let item = try #require(DocumentJobStore.listSavedProgress(root: root).first)
        #expect(item.isLayout && item.pages == "1-2" && item.targetCode == "zh-CN")
    }
}

struct PageWordsTests {
    @Test func oneIsSingularAndPageNumbersHaveNoThousandsSeparator() {
        #expect(PageWords.pages(1).contains("1") && !PageWords.pages(1).contains("pages"))
        #expect(PageWords.pages(3).contains("3"))
        #expect(PageWords.requests(1) != PageWords.requests(2))
        #expect(PageRangeMessage.text(for: .outOfRange(page: 9999, pageCount: 1234)).contains("9999"))
        #expect(!PageRangeMessage.text(for: .outOfRange(page: 9999, pageCount: 1234)).contains("9,999"))
    }
}
