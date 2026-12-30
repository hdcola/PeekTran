import Foundation
import Testing
@testable import PeekTranCore

/// Real download + real in-process inference. Off by default (multi-GB
/// download, needs Metal); run with
/// `PEEKTRAN_RUN_MODEL_TESTS=1 swift test --filter LocalModelIntegrationTests`.
/// `PEEKTRAN_TEST_CACHE_DIR` reuses an already-downloaded cache between runs;
/// `PEEKTRAN_TEST_VARIANT` picks a catalog id (default: the Q4_K_M variant).
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PEEKTRAN_RUN_MODEL_TESTS"] == "1"))
struct LocalModelIntegrationTests {
    private func cacheDirectory() -> URL {
        if let path = ProcessInfo.processInfo.environment["PEEKTRAN_TEST_CACHE_DIR"] {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("PeekTranModelIntegration-\(UUID().uuidString)", isDirectory: true)
    }

    private func variant() -> ModelVariant {
        LocalModelCatalog.variant(id: ProcessInfo.processInfo.environment["PEEKTRAN_TEST_VARIANT"])
            ?? LocalModelCatalog.defaultVariant
    }

    @Test func downloadsVerifiesAndTranslatesInProcess() async throws {
        let manager = ModelDownloadManager(cacheDirectory: cacheDirectory())
        let variant = variant()
        let url = try await manager.ensureDownloaded(variant)
        #expect(manager.isDownloaded(variant))

        let runtime = LocalModelRuntime()
        let translator = LocalModelTranslator(runtime: runtime, modelURL: url)

        let toChinese = try await translator.translate(
            TranslationRequest(text: "The quick brown fox jumps over the lazy dog.", sourceCode: "en", targetCode: "zh-CN"))
        print("en→zh-CN:", toChinese)
        #expect(toChinese.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) })

        let toEnglish = try await translator.translate(
            TranslationRequest(text: "今天天气很好，我们去公园散步吧。", sourceCode: "zh-CN", targetCode: "en-US"))
        print("zh-CN→en-US:", toEnglish)
        #expect(toEnglish.unicodeScalars.contains { $0.properties.isAlphabetic && $0.isASCII })
        #expect(!toEnglish.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) })

        // Placeholders (URLs) survive masking and restoring.
        let withURL = try await translator.translate(
            TranslationRequest(text: "See https://example.com/a?b=1 for details.", sourceCode: "en", targetCode: "fr-FR"))
        print("en→fr-FR:", withURL)
        #expect(withURL.contains("https://example.com/a?b=1"))

        await runtime.unload()
        HYMT15Translator.unloadAll()
    }
}
