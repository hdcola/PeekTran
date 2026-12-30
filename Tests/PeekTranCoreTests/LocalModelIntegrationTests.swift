import Foundation
import Testing
@testable import PeekTranCore

/// Real download + real in-process inference. Off by default (multi-GB
/// download, needs Metal); run with
/// `PEEKTRAN_RUN_MODEL_TESTS=1 swift test --filter LocalModelIntegrationTests`.
/// `PEEKTRAN_TEST_CACHE_DIR` reuses an already-downloaded cache between runs;
/// `PEEKTRAN_TEST_VARIANT` picks a catalog id (default: the Q4_K_M variant).
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PEEKTRAN_RUN_MODEL_TESTS"] == "1"))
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

    /// Resident footprint of this process, in MB (what the OS charges us for).
    private func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
    }

    /// Prints sample translations with timings, for comparing models by hand:
    /// `PEEKTRAN_RUN_MODEL_TESTS=1 PEEKTRAN_TEST_CACHE_DIR=<dir> swift test --filter benchmarkSamples`.
    @Test func benchmarkSamples() async throws {
        let manager = ModelDownloadManager(cacheDirectory: cacheDirectory())
        let variant = variant()
        let url = try await manager.ensureDownloaded(variant)
        let runtime = LocalModelRuntime()
        let translator = LocalModelTranslator(runtime: runtime, modelURL: url)
        let baseline = footprintMB()
        let samples: [(String, String, String, String)] = [
            ("en→zh", "en", "zh-CN", "The meeting has been moved to Thursday afternoon, so please update your calendar and send me the revised agenda before then."),
            ("en→zh", "en", "zh-CN", "Machine translation has improved dramatically, but idioms such as \"it's raining cats and dogs\" still trip it up."),
            ("zh→en", "zh-CN", "en-US", "这家小店的面条做得特别筋道，老板每天凌晨四点就开始和面。"),
            ("zh→en", "zh-CN", "en-US", "请在下周五之前提交报销单，逾期将无法处理。"),
            ("en→fr", "en", "fr-FR", "Could you tell me how to get to the train station? I am afraid I will miss the last train."),
            ("en→ja", "en", "ja-JP", "Thank you very much for your help yesterday. I really appreciate it."),
            ("ja→en", "ja", "en-US", "今日は天気がいいので、散歩に行きましょう。"),
        ]
        // Warm-up, so load time is not charged to the first sample.
        let loadStart = Date()
        _ = try await translator.translate(TranslationRequest(text: "Hello.", sourceCode: "en", targetCode: "fr-FR"))
        print("BENCH \(variant.id) load+first: \(String(format: "%.2f", Date().timeIntervalSince(loadStart))) s, footprint \(footprintMB()) MB (baseline \(baseline) MB)")
        for (label, source, target, text) in samples {
            let start = Date()
            let out = try await translator.translate(TranslationRequest(text: text, sourceCode: source, targetCode: target))
            let elapsed = Date().timeIntervalSince(start)
            print("BENCH \(variant.id) \(label) [\(String(format: "%.2f", elapsed)) s, \(out.count) chars]: \(out)")
        }
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        print("BENCH \(variant.id) footprint after: \(footprintMB()) MB, peak RSS \(Int(usage.ru_maxrss) / 1_048_576) MB")
        await runtime.unload()
        HYMT3Translator.unloadAll()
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
        HYMT3Translator.unloadAll()
    }
}

/// Real in-process inference on an already downloaded model, streaming.
/// `PEEKTRAN_TEST_MODEL_PATH=/path/to/hymt15-….gguf swift test --filter LocalModelStreamingIntegrationTests`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PEEKTRAN_TEST_MODEL_PATH"] != nil))
struct LocalModelStreamingIntegrationTests {
    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        var values: [String] { lock.withLock { all } }
        func add(_ text: String) { lock.withLock { all.append(text) } }
    }

    private var modelURL: URL { URL(fileURLWithPath: ProcessInfo.processInfo.environment["PEEKTRAN_TEST_MODEL_PATH"] ?? "") }

    @Test func partialsGrowWithoutBrokenCharactersOrPlaceholders() async throws {
        let runtime = LocalModelRuntime()
        let translator = LocalModelTranslator(runtime: runtime, modelURL: modelURL)
        let partials = Collected()
        let final = try await translator.translateStreaming(
            TranslationRequest(text: "See https://example.com/a?b=1 and run --verbose for details.", sourceCode: "en", targetCode: "zh-CN")
        ) { partials.add($0) }
        let values = partials.values
        print("streamed \(values.count) partials; final:", final)
        #expect(values.count > 3)
        #expect(!values.contains { $0.contains("\u{FFFD}") || $0.contains("⟦") || $0.contains("⟧") })
        #expect(final.contains("https://example.com/a?b=1"))
        // The panel only ever sees the text grow.
        for (earlier, later) in zip(values, values.dropFirst()) { #expect(later.hasPrefix(earlier), "\(earlier) → \(later)") }
        #expect(final.hasPrefix(values.last ?? "") || (values.last ?? "").hasPrefix(final))

        // Cancelling stops generation promptly.
        let started = Date()
        let slow = Task {
            try await translator.translateStreaming(
                TranslationRequest(text: String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 12), sourceCode: "en", targetCode: "zh-CN")
            ) { _ in }
        }
        try await Task.sleep(nanoseconds: 700_000_000)
        slow.cancel()
        await #expect(throws: CancellationError.self) { _ = try await slow.value }
        #expect(Date().timeIntervalSince(started) < 5)
        await runtime.unload()
        HYMT3Translator.unloadAll()
    }
}
