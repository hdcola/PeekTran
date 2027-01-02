import Foundation

/// One piece of text to translate. `sourceCode` is nil when the language
/// could not be detected; `targetCode` is a `LanguageCatalog`-style tag.
public struct TranslationRequest: Equatable, Sendable {
    public var text: String
    public var sourceCode: String?
    public var targetCode: String

    public init(text: String, sourceCode: String?, targetCode: String) {
        self.text = text
        self.sourceCode = sourceCode
        self.targetCode = targetCode
    }
}

/// The seam every translation backend plugs into.
///
/// Three implementations ship: `AppleTranslationTranslator` (the system Translation
/// framework), `OpenAICompatibleTranslator` (the "custom API"
/// backend) and `LocalModelTranslator` (HY-MT3 in-process via llama.cpp). A
/// shared node on another machine (M3, which is just an OpenAI-compatible
/// endpoint) slots in behind the same protocol — `SelectionTranslator` never knows which one it
/// is talking to.
public protocol TextTranslator: Sendable {
    func translate(_ request: TranslationRequest) async throws -> String

    /// Like `translate`, but reports the translation as it grows. Each call of
    /// `onPartial` carries the **whole text so far** (not a delta), so a
    /// consumer can simply replace what it shows; calls arrive in order, from
    /// any thread. The return value is the final text and is authoritative: it
    /// may differ from the last partial (placeholders restored, wrapping quotes
    /// stripped). Cancelling the calling task stops the work.
    ///
    /// A backend that cannot produce partial text keeps the default, which
    /// translates as a whole and reports the result once.
    func translateStreaming(
        _ request: TranslationRequest, onPartial: @escaping @Sendable (String) -> Void
    ) async throws -> String
}

extension TextTranslator {
    public func translateStreaming(
        _ request: TranslationRequest, onPartial: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        let text = try await translate(request)
        onPartial(text)
        return text
    }
}

/// Whether the panel shows a translation while it is being generated.
/// On by default; the toggle lives in Settings → Translation Backend.
public enum StreamingPreference {
    public static let key = "org.hdcola.peektran.streaming.enabled"

    public static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }

    public static func setEnabled(_ enabled: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: key)
    }
}

/// Which backend the user picked — exactly one at a time. Shared nodes are
/// configured as a custom API (decision 2).
public enum TranslationBackendKind: String, CaseIterable, Identifiable, Sendable {
    case localModel
    case customAPI
    /// Apple's Translation framework (on-device language packs).
    case appleTranslation

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .localModel: return String(localized: "Local model")
        case .customAPI: return String(localized: "Custom API")
        case .appleTranslation: return String(localized: "Apple Translation")
        }
    }

    /// Whether the panel can show this backend's translation as it is written.
    /// Apple's framework answers a whole string, so it cannot.
    public var supportsStreaming: Bool { self != .appleTranslation }
}

/// Hands out the translator for the current settings. Asked once per
/// translation so a settings change applies to the very next one.
public protocol TextTranslatorProvider: Sendable {
    /// Throws `TranslationError.notConfigured` (or a backend-specific error)
    /// when no translator can be built yet.
    func makeTranslator() throws -> TextTranslator
}

/// Why a translation didn't produce text.
public enum TranslationError: Error, Equatable, Sendable {
    case notConfigured
    /// The user did not let PeekTran read the saved key.
    case keyAccessDenied
    /// A question about the saved key is already on screen.
    case keyAccessPending
    /// 401/403: the key is wrong or lacks access.
    case unauthorized
    case http(Int)
    case timeout
    case network
    /// A shared node (or other server on this Mac / a private network) did not
    /// answer: off, asleep, wrong address, or not on the same network. Carries the address.
    case nodeUnreachable(String)
    case emptyResponse
    /// Cut off by max_tokens before any answer (usually a thinking model).
    case truncated
    /// Plain http to a host that is not on this Mac or a private network.
    case insecureEndpoint
    /// The local model could not load or run; carries a readable reason.
    case localModel(String)
    /// The local backend is selected but its weights are not on disk yet.
    case modelNotDownloaded
    /// Apple Translation does not offer this language pair; carries both language names.
    case appleUnsupportedPair(source: String, target: String)
    /// Apple Translation supports the pair but a language pack must be downloaded first.
    case appleLanguagePackMissing(source: String, target: String)
    /// The text's language could not be detected, which Apple Translation needs.
    case appleCannotIdentifyLanguage
    /// Any other failure reported by the Translation framework.
    case appleTranslation(String)

    public var message: String {
        switch self {
        case .notConfigured: return String(localized: "Setup is incomplete")
        case .keyAccessDenied: return String(localized: "PeekTran was not allowed to read the saved API Key. The Key is still saved. Open Settings → Translation Backend and press “Allow Access”.")
        case .keyAccessPending: return String(localized: "Answer the question about the saved API Key first, then try again.")
        case .unauthorized: return String(localized: "Check your API key")
        case .http(429): return String(localized: "The shared node is busy right now; try again in a moment")
        case .http(413): return String(localized: "The text is too long for this service")
        case .http(503): return String(localized: "The service is not ready (a shared node may not have its model downloaded yet)")
        case .http(let code): return String(localized: "The service returned HTTP \(code)")
        case .nodeUnreachable(let address): return String(localized: "Can't reach \(address). Check that the Mac sharing the model is on and awake, that sharing is turned on, and that you are on the same network or Tailscale.")
        case .timeout: return String(localized: "Request timed out")
        case .network: return String(localized: "Network error")
        case .emptyResponse: return String(localized: "The service returned no content")
        case .localModel(let reason): return reason
        case .modelNotDownloaded: return String(localized: "The local model (HY-MT3) is not downloaded yet. Download it in Settings → Model Library.")
        case .appleUnsupportedPair(let source, let target): return String(localized: "Apple Translation can't translate \(source) to \(target). Choose other languages, or switch to another translation backend in Settings → Translation Backend.")
        case .appleLanguagePackMissing(let source, let target): return String(localized: "The \(source) / \(target) language pack for Apple Translation is not downloaded yet. Download it in Settings → Translation Backend.")
        case .appleCannotIdentifyLanguage: return String(localized: "Apple Translation could not tell what language this text is in")
        case .appleTranslation(let reason): return String(localized: "Apple Translation failed: \(reason)")
        case .truncated: return String(localized: "Output was cut off. This may be a reasoning model: switch to a non-reasoning model, or turn off thinking on the server")
        case .insecureEndpoint: return String(localized: "Plain http is only allowed for this Mac, your local network and Tailscale; use an https address for any other server")
        }
    }
}

extension TranslationError {
    /// True when `text` (an error message shown in the panel or the document window, possibly
    /// wrapped in "Translation failed: …") is the "language pack not downloaded" message. Works
    /// in every interface language because it matches the localized message around the two names.
    public static func isLanguagePackMissingMessage(_ text: String) -> Bool {
        let marker1 = "\u{1}", marker2 = "\u{2}"
        let template = TranslationError.appleLanguagePackMissing(source: marker1, target: marker2).message
        let parts = template.components(separatedBy: CharacterSet(charactersIn: marker1 + marker2)).filter { !$0.isEmpty }
        guard !parts.isEmpty else { return false }
        var rest = Substring(text)
        for part in parts {
            guard let range = rest.range(of: part) else { return false }
            rest = rest[range.upperBound...]
        }
        return true
    }
}

extension TranslationError: LocalizedError {
    public var errorDescription: String? { message }
}
