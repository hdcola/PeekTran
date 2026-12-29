import Foundation
import Testing
@testable import PeekTranCore

/// Records every request and answers with `"<target>:<text>"`.
private final class FakeTranslator: TextTranslator, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [TranslationRequest] = []
    var failure: Error?
    var requests: [TranslationRequest] { lock.withLock { stored } }

    func translate(_ request: TranslationRequest) async throws -> String {
        lock.withLock { stored.append(request) }
        if let failure { throw failure }
        return "\(request.targetCode):\(request.text)"
    }
}

private struct FakeProvider: TextTranslatorProvider {
    let translator: FakeTranslator?
    func makeTranslator() throws -> TextTranslator {
        guard let translator else { throw TranslationError.notConfigured }
        return translator
    }
}

@MainActor
@Suite struct SelectionTranslatorTests {
    private func make(_ fake: FakeTranslator? = FakeTranslator()) -> SelectionTranslator {
        SelectionTranslator(
            provider: FakeProvider(translator: fake),
            languages: LanguagePreferences(defaults: makeTestDefaults()))
    }

    private func settled(_ translator: SelectionTranslator) async {
        for _ in 0..<400 where translator.isBusy {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func translatesEachParagraphAndKeepsLayout() async {
        let fake = FakeTranslator()
        let translator = make(fake)
        translator.load("Hello there.\n\nSecond paragraph here.")
        await settled(translator)
        #expect(translator.phase == .completed)
        #expect(translator.resultText == "zh-CN:Hello there.\n\nzh-CN:Second paragraph here.")
        #expect(fake.requests.map(\.text) == ["Hello there.", "Second paragraph here."])
        #expect(translator.finishedTranslationCount == 1)
    }

    @Test func textInMyLanguageGoesToForeignLanguage() async {
        let fake = FakeTranslator()
        let translator = make(fake)
        translator.load("今天天气很好，我们去公园散步吧。")
        await settled(translator)
        #expect(translator.targetCode == "en-US")
        #expect(fake.requests.first?.targetCode == "en-US")
        #expect(fake.requests.first?.sourceCode.map { SelectionLanguageDirection.isSameLanguage($0, "zh-CN") } == true)
    }

    @Test func overrideTargetWinsUntilNextSelection() async {
        let fake = FakeTranslator()
        let translator = make(fake)
        translator.load("The quick brown fox jumps over the lazy dog.")
        await settled(translator)
        #expect(translator.targetCode == "zh-CN")

        translator.targetOverrideCode = "ja-JP"
        translator.translate()
        await settled(translator)
        #expect(translator.targetCode == "ja-JP")
        #expect(translator.resultText.hasPrefix("ja-JP:"))

        translator.load("A different selection that is long enough to detect.")
        await settled(translator)
        #expect(translator.targetOverrideCode == nil)
        #expect(translator.targetCode == "zh-CN")
    }

    @Test func sameSelectionKeepsExistingResult() async {
        let fake = FakeTranslator()
        let translator = make(fake)
        translator.load("Hello there, how are you today?")
        await settled(translator)
        translator.load("  Hello there, how are you today?  \n")
        await settled(translator)
        #expect(fake.requests.count == 1)
    }

    @Test func emptyLoadIsIgnored() async {
        let fake = FakeTranslator()
        let translator = make(fake)
        translator.load("  \n ")
        #expect(translator.phase == .idle)
        #expect(fake.requests.isEmpty)
    }

    @Test func editingSourceMarksResultStale() async {
        let translator = make()
        translator.load("Hello there, how are you today?")
        await settled(translator)
        #expect(!translator.isResultStale)
        translator.sourceText += " Fine."
        #expect(translator.isResultStale)
    }

    @Test func backendErrorSurfacesAsFailureWithReadableMessage() async {
        let fake = FakeTranslator()
        fake.failure = TranslationError.unauthorized
        let translator = make(fake)
        translator.load("Hello there, how are you today?")
        await settled(translator)
        guard case .failed(let message) = translator.phase else {
            Issue.record("expected a failure, got \(translator.phase)")
            return
        }
        #expect(message.contains(TranslationError.unauthorized.message))
        #expect(translator.resultText.isEmpty)
        #expect(translator.finishedTranslationCount == 0)
    }

    @Test func missingBackendFailsWithSetupHintAndNoRequest() async {
        let translator = make(nil)
        translator.load("Hello there, how are you today?")
        guard case .failed(let message) = translator.phase else {
            Issue.record("expected a failure, got \(translator.phase)")
            return
        }
        #expect(message.contains("Settings"))
        #expect(!translator.isBusy)
    }

    @Test func cancelKeepsWhatFinishedAndNeverCompletesLater() async {
        let fake = FakeTranslator()
        let translator = make(fake)
        translator.load("First paragraph.\n\nSecond paragraph.")
        translator.cancel()
        #expect(!translator.isBusy)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(translator.finishedTranslationCount == 0)
        #expect(translator.phase != .completed || !translator.resultText.isEmpty)
    }

    @Test func retranslatingReplacesTheResult() async {
        let fake = FakeTranslator()
        let translator = make(fake)
        translator.load("Hello there, how are you today?")
        await settled(translator)
        translator.translate()
        await settled(translator)
        #expect(fake.requests.count == 2)
        #expect(translator.finishedTranslationCount == 2)
        #expect(translator.resultText == "zh-CN:Hello there, how are you today?")
    }
}

@MainActor
@Suite struct LanguagePreferencesTests {
    @Test func defaultsAndPersistence() {
        let defaults = makeTestDefaults()
        let languages = LanguagePreferences(defaults: defaults)
        #expect(languages.myLanguageCode == "zh-CN")
        #expect(languages.foreignLanguageCode == "en-US")
        languages.myLanguageCode = "ja-JP"
        languages.foreignLanguageCode = "fr-FR"
        let restored = LanguagePreferences(defaults: defaults)
        #expect(restored.myLanguageCode == "ja-JP")
        #expect(restored.foreignLanguageCode == "fr-FR")
    }

    @Test func blankStoredValuesFallBackToDefaults() {
        let defaults = makeTestDefaults()
        defaults.set("  ", forKey: PersistedLanguageKey.myLanguageCode)
        #expect(LanguagePreferences(defaults: defaults).myLanguageCode == "zh-CN")
    }

    @Test func usesThePeekTranNamespace() {
        #expect(PersistedLanguageKey.myLanguageCode.hasPrefix("org.hdcola.peektran."))
        #expect(CustomAPISettings.baseURLKey.hasPrefix("org.hdcola.peektran."))
    }
}

@Suite struct PanelFocusPolicyTests {
    private let shown = Date(timeIntervalSince1970: 1000)

    private func policy(
        hasBeenKey: Bool = true, isKey: Bool = false, notice: Bool = false, busy: Bool = false
    ) -> PanelFocusPolicy {
        PanelFocusPolicy(shownAt: shown, hasBeenKey: hasBeenKey, isKey: isKey, hasPendingNotice: notice, isBusyOrFailed: busy)
    }

    private var later: Date { shown.addingTimeInterval(2) }

    @Test func hidesWhenFocusReallyLeft() {
        #expect(policy().shouldHide(now: later))
    }

    @Test func staysWhileKey() {
        #expect(!policy(isKey: true).shouldHide(now: later))
    }

    @Test func ignoresFocusLossWhileSettlingAfterShow() {
        #expect(!policy().shouldHide(now: shown.addingTimeInterval(0.1)))
        #expect(policy().shouldHide(now: shown.addingTimeInterval(PanelFocusPolicy.settleInterval + 0.01)))
    }

    @Test func neverHidesAPanelThatWasNeverKey() {
        #expect(!policy(hasBeenKey: false).shouldHide(now: later))
    }

    @Test func staysUpWhileANoticeOrFailureNeedsReading() {
        #expect(!policy(notice: true).shouldHide(now: later))
        #expect(!policy(busy: true).shouldHide(now: later))
    }
}
