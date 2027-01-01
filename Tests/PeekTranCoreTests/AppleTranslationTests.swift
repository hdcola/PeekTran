import Foundation
import Testing
import Translation
@testable import PeekTranCore

private final class FakeEngine: AppleTranslationEngine, @unchecked Sendable {
    var statuses: [String: AppleLanguageStatus] = [:]
    var fallback: AppleLanguageStatus = .installed
    var output = "译文"
    var failure: Error?
    private(set) var calls: [(text: String, source: String, target: String)] = []

    func status(from source: Locale.Language, to target: Locale.Language) async -> AppleLanguageStatus {
        statuses["\(source.minimalIdentifier)>\(target.minimalIdentifier)"] ?? fallback
    }

    func translate(_ text: String, from source: Locale.Language, to target: Locale.Language) async throws -> String {
        calls.append((text, source.minimalIdentifier, target.minimalIdentifier))
        if let failure { throw failure }
        return output
    }
}

@Suite("Apple Translation backend")
struct AppleTranslationTests {
    @Test("tags map to the identifiers the framework knows")
    func mapping() {
        #expect(AppleLanguageMapping.identifier(forCode: "zh-CN") == "zh-Hans")
        #expect(AppleLanguageMapping.identifier(forCode: "zh-Hans") == "zh-Hans")
        #expect(AppleLanguageMapping.identifier(forCode: "zh-TW") == "zh-Hant")
        #expect(AppleLanguageMapping.identifier(forCode: "zh-Hant") == "zh-Hant")
        #expect(AppleLanguageMapping.identifier(forCode: "en-US") == "en-US")
        #expect(AppleLanguageMapping.identifier(forCode: "pt_PT") == "pt-PT")
        #expect(AppleLanguageMapping.isSame("en-US", "en"))
        #expect(!AppleLanguageMapping.isSame("zh-CN", "zh-TW"))
    }

    @Test("an installed pair is translated in the detected direction")
    func installed() async throws {
        let engine = FakeEngine()
        let result = try await AppleTranslationTranslator(engine: engine)
            .translate(TranslationRequest(text: "Hello", sourceCode: "en", targetCode: "zh-CN"))
        #expect(result == "译文")
        #expect(engine.calls.count == 1)
        #expect(engine.calls[0].source == "en")
        #expect(engine.calls[0].target == "zh")
    }

    @Test("a missing language pack is reported, not downloaded")
    func packMissing() async {
        let engine = FakeEngine()
        engine.fallback = .needsDownload
        await #expect(throws: TranslationError.appleLanguagePackMissing(source: "English", target: "Simplified Chinese")) {
            try await AppleTranslationTranslator(engine: engine)
                .translate(TranslationRequest(text: "Hello", sourceCode: "en", targetCode: "zh-CN"))
        }
        #expect(engine.calls.isEmpty)
    }

    @Test("an unsupported language says which pair")
    func unsupported() async {
        let engine = FakeEngine()
        engine.fallback = .unsupported
        await #expect(throws: TranslationError.appleUnsupportedPair(source: "English", target: "Cantonese")) {
            try await AppleTranslationTranslator(engine: engine)
                .translate(TranslationRequest(text: "Hello", sourceCode: "en", targetCode: "yue-CN"))
        }
        #expect(engine.calls.isEmpty)
    }

    @Test("text whose language is unknown cannot be translated")
    func unknownSource() async {
        let engine = FakeEngine()
        await #expect(throws: TranslationError.appleCannotIdentifyLanguage) {
            try await AppleTranslationTranslator(engine: engine)
                .translate(TranslationRequest(text: "?", sourceCode: nil, targetCode: "zh-CN"))
        }
    }

    @Test("text already in the target language is returned untouched")
    func sameLanguage() async throws {
        let engine = FakeEngine()
        let result = try await AppleTranslationTranslator(engine: engine)
            .translate(TranslationRequest(text: "Hello", sourceCode: "en", targetCode: "en-US"))
        #expect(result == "Hello")
        #expect(engine.calls.isEmpty)
    }

    @Test("an empty answer is an error")
    func emptyAnswer() async {
        let engine = FakeEngine()
        engine.output = "  "
        await #expect(throws: TranslationError.emptyResponse) {
            try await AppleTranslationTranslator(engine: engine)
                .translate(TranslationRequest(text: "Hello", sourceCode: "en", targetCode: "zh-CN"))
        }
    }

    @Test("framework errors become readable PeekTran errors")
    func errorMapping() async {
        let notInstalled = FakeEngine()
        notInstalled.failure = Translation.TranslationError.notInstalled
        await #expect(throws: TranslationError.appleLanguagePackMissing(source: "English", target: "Simplified Chinese")) {
            try await AppleTranslationTranslator(engine: notInstalled)
                .translate(TranslationRequest(text: "Hello", sourceCode: "en", targetCode: "zh-CN"))
        }
        let pairing = FakeEngine()
        pairing.failure = Translation.TranslationError.unsupportedLanguagePairing
        await #expect(throws: TranslationError.appleUnsupportedPair(source: "English", target: "Simplified Chinese")) {
            try await AppleTranslationTranslator(engine: pairing)
                .translate(TranslationRequest(text: "Hello", sourceCode: "en", targetCode: "zh-CN"))
        }
        let other = FakeEngine()
        other.failure = Translation.TranslationError.internalError
        await #expect(throws: PeekTranCore.TranslationError.self) {
            try await AppleTranslationTranslator(engine: other)
                .translate(TranslationRequest(text: "Hello", sourceCode: "en", targetCode: "zh-CN"))
        }
    }

    @Test("it cannot stream: the default delivers the whole text once")
    func noStreaming() async throws {
        let engine = FakeEngine()
        let partials = PartialLog()
        let final = try await AppleTranslationTranslator(engine: engine)
            .translateStreaming(TranslationRequest(text: "Hello", sourceCode: "en", targetCode: "zh-CN")) { partials.add($0) }
        #expect(partials.values == ["译文"])
        #expect(final == "译文")
        #expect(!TranslationBackendKind.appleTranslation.supportsStreaming)
        #expect(TranslationBackendKind.localModel.supportsStreaming)
        #expect(TranslationBackendKind.customAPI.supportsStreaming)
    }

    @Test("readiness: ready, needs download, or unsupported with a readable pair")
    func readiness() async {
        let engine = FakeEngine()
        let ready = await AppleTranslationReadiness.check(myLanguageCode: "zh-CN", foreignLanguageCode: "en-US", engine: engine)
        #expect(ready == .ready)

        engine.statuses["en>zh"] = .needsDownload
        let download = await AppleTranslationReadiness.check(myLanguageCode: "zh-CN", foreignLanguageCode: "en-US", engine: engine)
        #expect(download == .needsDownload)

        engine.statuses["en>yue-CN"] = .unsupported
        let unsupported = await AppleTranslationReadiness.check(myLanguageCode: "yue-CN", foreignLanguageCode: "en-US", engine: engine)
        #expect(unsupported == .unsupported("Cantonese ↔ English"))
    }

    @Test("the backend choice persists, and the default is still the local model")
    @MainActor
    func persistence() {
        let defaults = makeTestDefaults()
        #expect(TranslationBackendSettings.load(from: defaults).kind == .localModel)
        var settings = TranslationBackendSettings()
        settings.kind = .appleTranslation
        settings.save(to: defaults)
        #expect(TranslationBackendSettings.load(from: defaults).kind == .appleTranslation)
        #expect(TranslationBackendKind.appleTranslation.rawValue == "appleTranslation")

        let configuration = TranslationBackendConfiguration(defaults: defaults)
        #expect(configuration.isConfigured)
        #expect(configuration.summary == "Apple Translation")
    }

    @Test("every Apple error has a message")
    func messages() {
        let errors: [PeekTranCore.TranslationError] = [
            .appleUnsupportedPair(source: "A", target: "B"), .appleLanguagePackMissing(source: "A", target: "B"),
            .appleCannotIdentifyLanguage, .appleTranslation("x"),
        ]
        for error in errors { #expect(!error.message.isEmpty) }
        #expect(PeekTranCore.TranslationError.appleUnsupportedPair(source: "A", target: "B").message.contains("A"))
    }
}

private final class PartialLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []
    var values: [String] { lock.withLock { storage } }
    func add(_ value: String) { lock.withLock { storage.append(value) } }
}

@Suite struct LanguagePackMessageTests {
    @Test func recognisesTheMissingPackMessageWithOrWithoutAPrefix() {
        let message = TranslationError.appleLanguagePackMissing(source: "English", target: "Japanese").message
        #expect(TranslationError.isLanguagePackMissingMessage(message))
        #expect(TranslationError.isLanguagePackMissingMessage("Translation failed: \(message)"))
    }

    @Test func ignoresOtherMessages() {
        #expect(!TranslationError.isLanguagePackMissingMessage(TranslationError.appleCannotIdentifyLanguage.message))
        #expect(!TranslationError.isLanguagePackMissingMessage(TranslationError.appleUnsupportedPair(source: "A", target: "B").message))
        #expect(!TranslationError.isLanguagePackMissingMessage(TranslationError.modelNotDownloaded.message))
        #expect(!TranslationError.isLanguagePackMissingMessage(""))
    }
}
