import Foundation

/// The "local model" backend: HY-MT3 running in this process through
/// llama.cpp. One translator is built per translation, but the loaded weights
/// live in `LocalModelRuntime`, so a build is cheap after the first one.
public struct LocalModelTranslator: TextTranslator {
    let runtime: LocalModelRuntime
    let modelURL: URL

    public init(runtime: LocalModelRuntime, modelURL: URL) {
        self.runtime = runtime
        self.modelURL = modelURL
    }

    public func translate(_ request: TranslationRequest) async throws -> String {
        try await run(request, onPartial: nil)
    }

    public func translateStreaming(
        _ request: TranslationRequest, onPartial: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        try await run(request, onPartial: onPartial)
    }

    private func run(_ request: TranslationRequest, onPartial: (@Sendable (String) -> Void)?) async throws -> String {
        let translator = try await runtime.translator(for: modelURL)
        let target = HYMT3Language.from(code: request.targetCode)
        let sourceIsChinese = request.sourceCode.map { HYMT3Language.from(code: $0).isChinese } ?? false
        do {
            let output = try await translator.translateText(
                request.text, target: target, sourceIsChinese: sourceIsChinese, onPartial: onPartial)
            guard !output.isEmpty else { throw TranslationError.emptyResponse }
            return output
        } catch let error as LocalModelError {
            throw TranslationError.localModel(error.localizedDescription)
        }
    }
}

/// Keeps at most one HY-MT3 model loaded, loading it on first use and
/// reloading when the user switches variant. Loading a GGUF takes a second or
/// two and ~1.5–2.5 GB of memory, so it must not happen per translation.
public actor LocalModelRuntime {
    public static let shared = LocalModelRuntime()

    private var current: (url: URL, translator: HYMT3Translator)?
    private var loading: (url: URL, task: Task<HYMT3Translator, Error>)?

    public init() {}

    func translator(for url: URL) async throws -> HYMT3Translator {
        if let current, current.url == url { return current.translator }
        if let loading, loading.url == url { return try await loading.task.value }
        // A different model was asked for: free the old weights first.
        current?.translator.unload()
        current = nil
        let task = Task { () -> HYMT3Translator in
            let translator = HYMT3Translator()
            try await translator.loadModel(at: url)
            return translator
        }
        loading = (url, task)
        do {
            let translator = try await task.value
            if loading?.url == url {
                current = (url, translator)
                loading = nil
            }
            return translator
        } catch {
            if loading?.url == url { loading = nil }
            throw error
        }
    }

    /// Frees the weights. Called when the app quits (ggml's Metal backend
    /// asserts at exit if its resources are still live).
    public func unload() {
        current?.translator.unload()
        current = nil
    }

    public var isLoaded: Bool { current != nil }

    func isCurrent(_ translator: HYMT3Translator) -> Bool { current?.translator === translator }

    /// Synchronous variant for `applicationWillTerminate`, which cannot await.
    public nonisolated static func unloadAllSync() {
        HYMT3Translator.unloadAll()
    }
}
