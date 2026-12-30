import Foundation

/// The "local model" backend: HY-MT1.5 running in this process through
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
        let translator = try await runtime.translator(for: modelURL)
        let target = HYMT15Language.from(code: request.targetCode)
        let sourceIsChinese = request.sourceCode.map { HYMT15Language.from(code: $0).isChinese } ?? false
        do {
            let output = try await translator.translateText(
                request.text, target: target, sourceIsChinese: sourceIsChinese)
            guard !output.isEmpty else { throw TranslationError.emptyResponse }
            return output
        } catch let error as LocalModelError {
            throw TranslationError.localModel(error.localizedDescription)
        }
    }
}

/// Keeps at most one HY-MT1.5 model loaded, loading it on first use and
/// reloading when the user switches variant. Loading a GGUF takes a second or
/// two and ~1.5–2.5 GB of memory, so it must not happen per translation.
public actor LocalModelRuntime {
    public static let shared = LocalModelRuntime()

    private var current: (url: URL, translator: HYMT15Translator)?
    private var loading: (url: URL, task: Task<HYMT15Translator, Error>)?

    public init() {}

    func translator(for url: URL) async throws -> HYMT15Translator {
        if let current, current.url == url { return current.translator }
        if let loading, loading.url == url { return try await loading.task.value }
        // A different model was asked for: free the old weights first.
        current?.translator.unload()
        current = nil
        let task = Task { () -> HYMT15Translator in
            let translator = HYMT15Translator()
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

    /// Synchronous variant for `applicationWillTerminate`, which cannot await.
    public nonisolated static func unloadAllSync() {
        HYMT15Translator.unloadAll()
    }
}
