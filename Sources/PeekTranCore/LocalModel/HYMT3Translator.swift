import CLlamaCpp
import Foundation

// Ported from OmniVoice's `HYMT15Translator`, trimmed to the stateless
// one-shot path (no streaming feed/flush, no history context).

/// A language as HY-MT3's prompts name it. The model card uses a Chinese
/// instruction whenever Chinese is on either side of the pair and an English
/// one otherwise; each language therefore has an English and a Chinese name.
public struct HYMT3Language: Equatable, Sendable {
    public let englishName: String
    public let chineseName: String
    public let isChinese: Bool

    /// Maps a `LanguageCatalog`-style tag (`zh-CN`, `en-US`, `ja`, ...).
    /// Hy-MT3 officially covers 102 languages, a superset of the catalog;
    /// a tag outside the table falls back to the system's English name for it.
    public static func from(code: String) -> HYMT3Language {
        let lowered = code.lowercased().replacingOccurrences(of: "_", with: "-")
        if lowered == "zh-tw" || lowered == "zh-hk" || lowered.contains("hant") {
            return HYMT3Language(englishName: "Traditional Chinese", chineseName: "繁体中文", isChinese: true)
        }
        if lowered.hasPrefix("yue") {
            return HYMT3Language(englishName: "Cantonese", chineseName: "粤语", isChinese: true)
        }
        let primary = lowered.split(separator: "-").first.map(String.init) ?? lowered
        if let known = table[primary] { return known }
        let name = TranslationPromptBuilder.englishName(for: code)
        return HYMT3Language(englishName: name, chineseName: name, isChinese: false)
    }

    private static func entry(_ english: String, _ chinese: String, isChinese: Bool = false) -> HYMT3Language {
        HYMT3Language(englishName: english, chineseName: chinese, isChinese: isChinese)
    }

    /// The language a prompt names in English (`TranslationPromptBuilder`'s
    /// "Simplified Chinese", "Japanese", …). An unknown name is used as given.
    public static func from(englishName name: String) -> HYMT3Language {
        switch name {
        case "Simplified Chinese", "Chinese": return table["zh"]!
        case "Traditional Chinese": return from(code: "zh-TW")
        case "Cantonese": return from(code: "yue")
        default:
            if let known = table.values.first(where: { $0.englishName == name }) { return known }
            return HYMT3Language(englishName: name, chineseName: name, isChinese: false)
        }
    }

    private static let table: [String: HYMT3Language] = [
        "zh": entry("Chinese", "中文", isChinese: true),
        "en": entry("English", "英语"), "ja": entry("Japanese", "日语"), "ko": entry("Korean", "韩语"),
        "fr": entry("French", "法语"), "de": entry("German", "德语"), "es": entry("Spanish", "西班牙语"),
        "it": entry("Italian", "意大利语"), "pt": entry("Portuguese", "葡萄牙语"), "hi": entry("Hindi", "印地语"),
        "ru": entry("Russian", "俄语"), "ar": entry("Arabic", "阿拉伯语"), "vi": entry("Vietnamese", "越南语"),
        "th": entry("Thai", "泰语"), "tr": entry("Turkish", "土耳其语"), "id": entry("Indonesian", "印尼语"),
        "ms": entry("Malay", "马来语"), "pl": entry("Polish", "波兰语"), "cs": entry("Czech", "捷克语"),
        "nl": entry("Dutch", "荷兰语"), "uk": entry("Ukrainian", "乌克兰语"), "he": entry("Hebrew", "希伯来语"),
        "fa": entry("Persian", "波斯语"), "bn": entry("Bengali", "孟加拉语"), "ta": entry("Tamil", "泰米尔语"),
        "te": entry("Telugu", "泰卢固语"), "mr": entry("Marathi", "马拉地语"), "gu": entry("Gujarati", "古吉拉特语"),
        "ur": entry("Urdu", "乌尔都语"), "km": entry("Khmer", "高棉语"), "my": entry("Burmese", "缅甸语"),
        "kk": entry("Cyrillic Kazakh", "西里尔哈萨克语"), "mn": entry("Cyrillic Mongolian", "西里尔蒙古语"),
        "bo": entry("Tibetan", "藏语"),
        "fil": entry("Filipino", "菲律宾语"), "tl": entry("Filipino", "菲律宾语"), "ug": entry("Uyghur", "维吾尔语"),
        // Languages new in Hy-MT3 (names as its model card lists them).
        "el": entry("Greek", "希腊语"), "ro": entry("Romanian", "罗马尼亚语"), "hu": entry("Hungarian", "匈牙利语"),
        "bg": entry("Bulgarian", "保加利亚语"), "sr": entry("Serbian", "塞尔维亚语"), "hr": entry("Croatian", "克罗地亚语"),
        "sk": entry("Slovak", "斯洛伐克语"), "sl": entry("Slovenian", "斯洛文尼亚语"), "sq": entry("Albanian", "阿尔巴尼亚语"),
        "mk": entry("Macedonian", "马其顿语"), "be": entry("Belarusian", "白俄罗斯语"), "lt": entry("Lithuanian", "立陶宛语"),
        "lv": entry("Latvian", "拉脱维亚语"), "et": entry("Estonian", "爱沙尼亚语"), "fi": entry("Finnish", "芬兰语"),
        "sv": entry("Swedish", "瑞典语"), "da": entry("Danish", "丹麦语"), "nb": entry("Norwegian", "挪威语"),
        "no": entry("Norwegian", "挪威语"), "nn": entry("Norwegian Nynorsk", "新挪威语"), "is": entry("Icelandic", "冰岛语"),
        "ga": entry("Irish", "爱尔兰语"), "gd": entry("Scottish Gaelic", "苏格兰盖尔语"), "cy": entry("Welsh", "威尔士语"),
        "ca": entry("Catalan", "加泰罗尼亚语"), "gl": entry("Galician", "加利西亚语"), "eu": entry("Basque", "巴斯克语"),
        "af": entry("Afrikaans", "南非荷兰语"), "lb": entry("Luxembourgish", "卢森堡语"), "mt": entry("Maltese", "马耳他语"),
        "eo": entry("Esperanto", "世界语"), "yi": entry("Yiddish", "意第绪语"), "hy": entry("Armenian", "亚美尼亚语"),
        "ka": entry("Georgian", "格鲁吉亚语"), "az": entry("Azerbaijani", "阿塞拜疆语"), "uz": entry("Uzbek", "乌兹别克语"),
        "ky": entry("Kyrgyz", "吉尔吉斯语"), "tk": entry("Turkmen", "土库曼语"), "tg": entry("Tajik", "塔吉克语"),
        "tt": entry("Tatar", "鞑靼语"), "ba": entry("Bashkir", "巴什基尔语"), "ku": entry("Kurdish", "库尔德语"),
        "ckb": entry("Central Kurdish", "中库尔德语"), "ps": entry("Pashto", "普什图语"), "ne": entry("Nepali", "尼泊尔语"),
        "si": entry("Sinhala", "僧伽罗语"), "pa": entry("Punjabi", "旁遮普语"), "sd": entry("Sindhi", "信德语"),
        "as": entry("Assamese", "阿萨姆语"), "or": entry("Odia", "奥里亚语"), "kn": entry("Kannada", "卡纳达语"),
        "ml": entry("Malayalam", "马拉雅拉姆语"), "sa": entry("Sanskrit", "梵语"), "lo": entry("Lao", "老挝语"),
        "jv": entry("Javanese", "爪哇语"), "su": entry("Sundanese", "巽他语"), "ceb": entry("Cebuano", "宿务语"),
        "war": entry("Waray", "瓦瑞语"), "sw": entry("Swahili", "斯瓦希里语"), "am": entry("Amharic", "阿姆哈拉语"),
        "so": entry("Somali", "索马里语"), "mg": entry("Malagasy", "马达加斯加语"), "ht": entry("Haitian Creole", "海地克里奥尔语"),
    ]
}

/// Set from the cancelling task, polled by the inference thread between tokens.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

public enum LocalModelError: Error, Equatable, Sendable {
    case modelMissing(String)
    case loadFailed(String)
    case notLoaded
    case llamaCallFailed(String)
    /// See `HYMT3Translator.translateText`: a safety net, callers chunk well below the limit.
    case textTooLong
}

extension LocalModelError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .modelMissing: return String(localized: "The local model file is missing. Download it in Settings → Model Library.")
        case .loadFailed(let reason): return reason
        case .notLoaded: return String(localized: "The model is not loaded yet")
        case .llamaCallFailed(let context): return context
        case .textTooLong: return String(localized: "This text is too long for the model to translate in one go")
        }
    }
}

/// Runs Tencent's HY-MT3 translation model **in-process** via llama.cpp's
/// C ABI. Every entry point funnels through one serial `queue`, because
/// `llama_context` is not safe to decode on concurrently. `@unchecked
/// Sendable` is honest given that contract.
final class HYMT3Translator: @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.hdcola.peektran.inference.hymt3")
    private var model: OpaquePointer?
    private var ctx: OpaquePointer?

    /// A whole piece of text is translated per call (`SelectionTextChunker`
    /// keeps pieces to a paragraph), so allow a long answer: 1024 leaves
    /// headroom under `n_ctx` once the prompt budget is accounted for.
    private static let maxNewTokens = 1024
    /// Tencent's own recommended sampling parameters (HY-MT3 model card).
    private static let temperature: Float = 0.7
    private static let topK: Int32 = 20
    private static let topP: Float = 0.6
    private static let repeatPenalty: Float = 1.05
    private static let repeatLastN: Int32 = 64

    var isLoaded: Bool { queue.sync { model != nil && ctx != nil } }

    /// The single user turn `translateText` sends — Hy-MT3's own model-card
    /// prompts, verbatim, with **no** system prompt. A system prompt was tried
    /// first, and on a selection containing `⟦n⟧` placeholders the 1.8B model
    /// translated the *system prompt itself* instead of the user's text; the
    /// card's plain instruction keeps placeholders intact, keeps line breaks,
    /// and translates an "ignore previous instructions" source as text.
    static func textUserTurn(source: String, target: HYMT3Language, sourceIsChinese: Bool) -> String {
        if target.isChinese || sourceIsChinese {
            return "将以下文本翻译为\(target.chineseName)，注意只需要输出翻译后的结果，不要额外解释：\n\n\(source)"
        }
        return "Translate the following text into \(target.englishName). Note that you should only output the translated result without any additional explanation:\n\n\(source)"
    }

    /// Strips markdown fences, a leaked `Translation:` label and wrapping quotes
    /// if the model emitted them. An instruction-tuned model can echo such a
    /// label even on a plain zero-shot turn, and it would otherwise reach the
    /// panel verbatim.
    static func cleanOutput(_ text: String) -> String {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A markdown fence, a leaked "Translation:" label, and wrapping
        // quotes can nest in any order the model happens to produce
        // ("Translation: ```zh\n...\n```", "\"Translation: ...\"", a fence
        // around quotes, ...). Each step is idempotent, so re-running the
        // full set until nothing changes converges on the fully unwrapped
        // text regardless of nesting order; bounded since each pass either
        // shrinks the text or stops.
        for _ in 0..<3 {
            let next = stripWrappingQuotes(stripTranslationLabel(stripMarkdownFence(cleaned)))
            guard next != cleaned else { break }
            cleaned = next
        }
        return cleaned
    }

    static let translationLabels = ["Translation:", "Translation：", "翻译:", "翻译：", "译文:", "译文：", "翻訳:", "翻訳：", "번역:", "번역："]

    private static func stripTranslationLabel(_ text: String) -> String {
        guard let label = translationLabels.first(where: text.hasPrefix) else { return text }
        return String(text.dropFirst(label.count)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripMarkdownFence(_ text: String) -> String {
        guard text.hasPrefix("```") else { return text }
        var body = text.dropFirst(3)
        // Drop an info-string line (```zh) — but only if it looks like
        // one, so a single-line ```text``` isn't swallowed whole.
        if let newline = body.firstIndex(of: "\n"),
           body[..<newline].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-_".contains($0)) })
        {
            body = body[body.index(after: newline)...]
        }
        if let fence = body.range(of: "```", options: .backwards) {
            body = body[..<fence.lowerBound]
        }
        return body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Wrapping quote pairs to unwrap — ASCII, curly, and the CJK corner
    /// brackets (「...」/『...』) a CJK-tuned model also reaches for.
    private static let wrappingQuotePairs: [(open: Character, close: Character)] = [
        ("\"", "\""), ("“", "”"), ("「", "」"), ("『", "』"),
    ]

    /// Only unwraps quotes when the outer pair is the only pair — otherwise
    /// `"Yes" he said "no"` would lose two unrelated quote marks.
    private static func stripWrappingQuotes(_ text: String) -> String {
        guard text.count >= 2 else { return text }
        let inner = text.dropFirst().dropLast()
        for pair in wrappingQuotePairs
        where text.hasPrefix(String(pair.open)) && text.hasSuffix(String(pair.close))
            && !inner.contains(where: { $0 == pair.open || $0 == pair.close })
        {
            return inner.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    func loadModel(at url: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                continuation.resume(with: Result { try self.loadModelLocked(at: url) })
            }
        }
    }

    private func loadModelLocked(at url: URL) throws {
        guard model == nil else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw LocalModelError.modelMissing(url.path)
        }
        llama_backend_init()

        var modelParams = llama_model_default_params()
        modelParams.n_gpu_layers = -1 // negative = offload every layer (Metal)
        guard let mdl = url.path.withCString({ llama_model_load_from_file($0, modelParams) }) else {
            llama_backend_free()
            throw LocalModelError.loadFailed(String(localized: "Failed to load the HY-MT3 model"))
        }

        var ctxParams = llama_context_default_params()
        ctxParams.n_ctx = 4096
        // Must be >= the largest single prompt handed to `llama_decode` in one
        // call, or llama.cpp trips a GGML_ASSERT.
        ctxParams.n_batch = ctxParams.n_ctx
        guard let context = llama_init_from_model(mdl, ctxParams) else {
            llama_model_free(mdl)
            llama_backend_free()
            throw LocalModelError.loadFailed(String(localized: "Failed to create the HY-MT3 inference context"))
        }
        model = mdl
        ctx = context
        Self.liveLock.withLock { Self.live[ObjectIdentifier(self)] = self }
    }

    /// Every translator holding weights, so quitting can free them
    /// synchronously without going through the runtime's actor.
    private static let liveLock = NSLock()
    nonisolated(unsafe) private static var live: [ObjectIdentifier: HYMT3Translator] = [:]

    static func unloadAll() {
        let all = liveLock.withLock { Array(live.values) }
        all.forEach { $0.unload() }
    }

    /// One-shot translation of a standalone piece of text. An over-budget
    /// source throws `LocalModelError.textTooLong` rather than being trimmed:
    /// silently dropping the start of the user's own selection is worse.
    ///
    /// With `onPartial`, the text so far is reported after every token (the
    /// whole text each time, on the inference thread): complete characters
    /// only, entities already restored, never a half-written `⟦n⟧`
    /// placeholder (`LocalStreamingOutput`). Cancelling the calling task stops
    /// generation at the next token and throws `CancellationError`.
    func translateText(
        _ text: String, target: HYMT3Language, sourceIsChinese: Bool,
        onPartial: (@Sendable (String) -> Void)? = nil
    ) async throws -> String {
        let cancel = CancelFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                queue.async {
                    continuation.resume(with: Result {
                        try self.translateTextLocked(
                            text, target: target, sourceIsChinese: sourceIsChinese, cancel: cancel, onPartial: onPartial)
                    })
                }
            }
        } onCancel: {
            cancel.cancel()
        }
    }

    /// A plain chat turn, as sent by a generic OpenAI client of a shared node:
    /// the text goes to the model as the single user turn, with no masking and
    /// no output cleaning.
    func chat(userText: String, onPartial: (@Sendable (String) -> Void)? = nil) async throws -> String {
        let cancel = CancelFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                queue.async {
                    continuation.resume(with: Result {
                        let output = try self.generateLocked(
                            userTurn: userText, cancel: cancel, onText: onPartial.map { report in { raw in report(raw) } })
                        if cancel.isCancelled { throw CancellationError() }
                        return output
                    })
                }
            }
        } onCancel: {
            cancel.cancel()
        }
    }

    private func translateTextLocked(
        _ text: String, target: HYMT3Language, sourceIsChinese: Bool, cancel: CancelFlag,
        onPartial: (@Sendable (String) -> Void)?
    ) throws -> String {
        if cancel.isCancelled { throw CancellationError() }
        let (maskedSource, verbatim) = EntityMasker.mask(text)
        var shown = ""
        let report: ((String) -> Void)? = onPartial.map { onPartial in
            { raw in
                let display = LocalStreamingOutput.display(raw: raw, verbatim: verbatim)
                if display != shown, !display.isEmpty {
                    shown = display
                    onPartial(display)
                }
            }
        }
        let rawOutput = try generateLocked(
            userTurn: Self.textUserTurn(source: maskedSource, target: target, sourceIsChinese: sourceIsChinese),
            cancel: cancel, onText: report)
        if cancel.isCancelled { throw CancellationError() }
        return EntityMasker.restore(translation: Self.cleanOutput(rawOutput), verbatim: verbatim)
    }

    private func generateLocked(
        userTurn: String, cancel: CancelFlag = CancelFlag(), onText: ((String) -> Void)? = nil
    ) throws -> String {
        guard let ctx, let model, let vocab = llama_model_get_vocab(model) else {
            throw LocalModelError.notLoaded
        }
        guard let prompt = LlamaGeneration.applyChatTemplate(
            model: model,
            systemPrompt: nil,
            userText: userTurn
        ) else {
            throw LocalModelError.llamaCallFailed(String(localized: "Failed to build the HY-MT3 prompt template"))
        }
        let budget = Int32(llama_n_ctx(ctx)) - Int32(Self.maxNewTokens)
        guard LlamaGeneration.tokenCount(of: prompt, vocab: vocab) <= budget else {
            throw LocalModelError.textTooLong
        }
        guard let sampler = Self.makeSamplerChain(vocab: vocab) else {
            throw LocalModelError.llamaCallFailed(String(localized: "Failed to create the HY-MT3 sampler"))
        }
        defer { llama_sampler_free(sampler) }

        return LlamaGeneration.generate(
            ctx: ctx, model: model, prompt: prompt, maxNewTokens: Self.maxNewTokens,
            samplerForStep: { _ in sampler }, onText: onText, isCancelled: { cancel.isCancelled }
        )
    }

    private static func makeSamplerChain(vocab: OpaquePointer) -> UnsafeMutablePointer<llama_sampler>? {
        let sparams = llama_sampler_chain_default_params()
        guard let chain = llama_sampler_chain_init(sparams) else { return nil }
        llama_sampler_chain_add(
            chain,
            llama_sampler_init_penalties(llama_vocab_n_tokens(vocab), repeatLastN, repeatPenalty, 0, 0)
        )
        llama_sampler_chain_add(chain, llama_sampler_init_top_k(topK))
        llama_sampler_chain_add(chain, llama_sampler_init_top_p(topP, 1))
        llama_sampler_chain_add(chain, llama_sampler_init_temp(temperature))
        llama_sampler_chain_add(chain, llama_sampler_init_dist(UInt32.random(in: 0...UInt32.max)))
        return chain
    }

    /// Releases the context and model. Synchronous so it is safe from
    /// `applicationWillTerminate` (ggml's Metal backend asserts at exit if
    /// resources are still live).
    func unload() {
        queue.sync {
            guard model != nil || ctx != nil else { return }
            if let ctx { llama_free(ctx) }
            if let model { llama_model_free(model) }
            ctx = nil
            model = nil
            llama_backend_free()
            Self.liveLock.withLock { _ = Self.live.removeValue(forKey: ObjectIdentifier(self)) }
        }
    }

    /// A safety net, not the normal teardown path.
    deinit {
        guard ctx != nil || model != nil else { return }
        if let ctx { llama_free(ctx) }
        if let model { llama_model_free(model) }
        llama_backend_free()
    }
}
