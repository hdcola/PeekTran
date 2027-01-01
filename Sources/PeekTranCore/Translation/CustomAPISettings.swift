import Foundation

/// A service whose Base URL and default model are filled in for the user.
public enum APIPreset: String, CaseIterable, Identifiable, Sendable {
    case openAI, deepSeek, zhipu, ollama, peekTranNode, custom

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .openAI: return "OpenAI"
        case .deepSeek: return "DeepSeek"
        case .zhipu: return String(localized: "Zhipu")
        case .ollama: return String(localized: "Ollama (local)")
        case .peekTranNode: return String(localized: "PeekTran shared node")
        case .custom: return String(localized: "Custom")
        }
    }

    public var baseURL: String {
        switch self {
        case .openAI: return "https://api.openai.com/v1"
        case .deepSeek: return "https://api.deepseek.com/v1"
        case .zhipu: return "https://open.bigmodel.cn/api/paas/v4"
        case .ollama: return "http://localhost:11434/v1"
        case .peekTranNode, .custom: return ""
        }
    }

    public var defaultModel: String {
        switch self {
        case .openAI: return "gpt-4o-mini"
        case .deepSeek: return "deepseek-chat"
        case .zhipu: return "glm-4-flash"
        case .ollama: return "qwen2.5:7b"
        case .peekTranNode: return ShareService.modelID
        case .custom: return ""
        }
    }
}

/// The user's word on whether the model reads pictures. `auto` follows the last "Test vision" result for this
/// Base URL and model; a model that was never tested is not assumed to see. Model names are no evidence (the
/// OpenAI-compatible API has no capability field and new models appear every week).
public enum VisionSupport: String, CaseIterable, Identifiable, Sendable {
    case auto, yes, no
    public var id: String { rawValue }
}

/// The results of "Test vision", kept per Base URL + model.
public struct VisionTestMemory: Sendable {
    public static let key = "org.hdcola.peektran.api.visionTests"
    nonisolated(unsafe) private let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    static func entry(baseURL: String, model: String) -> String {
        baseURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() + "|" + model.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// nil: never tested.
    public func result(baseURL: String, model: String) -> Bool? {
        (defaults.dictionary(forKey: Self.key) as? [String: Bool])?[Self.entry(baseURL: baseURL, model: model)]
    }

    public func record(_ passed: Bool, baseURL: String, model: String) {
        var all = (defaults.dictionary(forKey: Self.key) as? [String: Bool]) ?? [:]
        all[Self.entry(baseURL: baseURL, model: model)] = passed
        defaults.set(all, forKey: Self.key)
    }
}

/// The user's custom-API configuration, minus the API key (that lives in the
/// Keychain — see `APICredentialStore`). A node shared by another PeekTran
/// (M3) is configured here too: it is just an OpenAI-compatible endpoint.
public struct CustomAPISettings: Equatable, Sendable {
    public static let presetKey = "org.hdcola.peektran.api.preset"
    public static let baseURLKey = "org.hdcola.peektran.api.baseURL"
    public static let modelKey = "org.hdcola.peektran.api.model"
    public static let extraKey = "org.hdcola.peektran.api.extra"
    public static let timeoutKey = "org.hdcola.peektran.api.timeout"
    public static let acknowledgedKey = "org.hdcola.peektran.api.acknowledged"
    public static let visionKey = "org.hdcola.peektran.api.vision"

    public static let timeoutRange: ClosedRange<Int> = 5...120
    public static let defaultTimeout = 30
    public static let maxExtraLength = TranslationPromptBuilder.maxExtraLength

    public var preset: APIPreset = .openAI
    public var baseURL: String = APIPreset.openAI.baseURL
    /// A model id is a single line; pasted or stored line breaks are dropped
    /// (see `singleLine`), or the service rejects it with a 400.
    public var model: String = APIPreset.openAI.defaultModel {
        didSet {
            let line = Self.singleLine(model)
            if line != model { model = line }
        }
    }
    /// Extra translation instructions (style, terminology).
    public var extra = ""
    /// Seconds; always within `timeoutRange`.
    public var timeoutSeconds = CustomAPISettings.defaultTimeout {
        didSet { timeoutSeconds = Self.clampTimeout(timeoutSeconds) }
    }
    /// The user has seen that the text they translate is sent to their service.
    public var hasAcknowledgedPrivacy = false
    /// Whether the model reads pictures (needed for layout-preserving PDF translation).
    public var vision: VisionSupport = .auto

    public init() {}

    public static func singleLine(_ text: String) -> String {
        guard text.contains(where: \.isNewline) else { return text }
        return text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
    }

    public static func clampTimeout(_ seconds: Int) -> Int {
        min(max(seconds, timeoutRange.lowerBound), timeoutRange.upperBound)
    }

    public static func load(from defaults: UserDefaults = .standard) -> CustomAPISettings {
        var settings = CustomAPISettings()
        if let preset = defaults.string(forKey: presetKey).flatMap(APIPreset.init) { settings.preset = preset }
        if let baseURL = defaults.string(forKey: baseURLKey) { settings.baseURL = baseURL }
        if let model = defaults.string(forKey: modelKey) { settings.model = model }
        settings.extra = String((defaults.string(forKey: extraKey) ?? "").prefix(maxExtraLength))
        if let timeout = defaults.object(forKey: timeoutKey) as? Int { settings.timeoutSeconds = timeout }
        settings.hasAcknowledgedPrivacy = defaults.bool(forKey: acknowledgedKey)
        if let vision = defaults.string(forKey: visionKey).flatMap(VisionSupport.init) { settings.vision = vision }
        return settings
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(preset.rawValue, forKey: Self.presetKey)
        defaults.set(baseURL, forKey: Self.baseURLKey)
        defaults.set(model, forKey: Self.modelKey)
        defaults.set(extra, forKey: Self.extraKey)
        defaults.set(timeoutSeconds, forKey: Self.timeoutKey)
        defaults.set(hasAcknowledgedPrivacy, forKey: Self.acknowledgedKey)
        defaults.set(vision.rawValue, forKey: Self.visionKey)
    }

    /// Picking a preset fills in its Base URL and model (custom keeps what is typed).
    public mutating func apply(preset: APIPreset) {
        self.preset = preset
        guard preset != .custom else { return }
        if preset.baseURL.isEmpty {
            // A node's address is typed by the user: keep it, but drop another
            // service's preset address so it can't be mistaken for the node's.
            if APIPreset.allCases.contains(where: { !$0.baseURL.isEmpty && $0.baseURL == baseURL }) { baseURL = "" }
        } else {
            baseURL = preset.baseURL
        }
        model = preset.defaultModel
    }

    /// The Base URL as a URL, when it is http(s) with a host.
    public var endpointBase: URL? {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host?.isEmpty == false
        else { return nil }
        return url
    }

    /// Whether the endpoint is on this Mac — no key needed.
    public var isLocalEndpoint: Bool {
        guard let host = endpointBase?.host?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }

    /// Plain http to somewhere other than this Mac or a private network
    /// (LAN, Tailscale — see `EndpointSecurity`). Such an endpoint is
    /// refused, not just warned about.
    public var usesInsecureRemoteEndpoint: Bool {
        guard let url = endpointBase else { return false }
        return !EndpointSecurity.allows(url)
    }

    /// Plain http to a private-network address: allowed, but worth a note.
    public var usesPlainHTTPOnPrivateNetwork: Bool {
        guard let url = endpointBase else { return false }
        return url.scheme?.lowercased() == "http" && EndpointSecurity.allows(url)
    }

    /// Everything needed to make a request is filled in. A key is required
    /// unless the endpoint is on this Mac.
    public func isConfigured(hasAPIKey: Bool) -> Bool {
        guard let base = endpointBase, EndpointSecurity.allows(base),
              !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return false }
        return hasAPIKey || isLocalEndpoint
    }

    /// Whether layout-preserving translation may use this model: "Yes" always, "No" never, "Auto" only after a test that passed.
    public func canReadImages(memory: VisionTestMemory = VisionTestMemory()) -> Bool {
        switch vision {
        case .yes: return true
        case .no: return false
        case .auto: return memory.result(baseURL: baseURL, model: model) == true
        }
    }
}
