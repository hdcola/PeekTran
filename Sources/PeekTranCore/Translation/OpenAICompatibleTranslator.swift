import Foundation

// The request/response handling (thinking-model controls, `<think>` stripping,
// 400 retry, timeouts) is carried over from OmniVoice's
// `OpenAICompatiblePolisher`, with the polish prompt replaced by a
// translation prompt.

/// The "custom API" backend: one non-streaming `chat/completions` request per
/// piece of text. The transport is injectable so tests never touch the network.
public struct OpenAICompatibleTranslator: TextTranslator {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public static let urlSessionTransport: Transport = { request in
        try await EndpointRedirectGuard.session.data(for: request)
    }

    public let baseURL: URL
    public let model: String
    public let apiKey: String?
    public let extra: String
    public let timeout: TimeInterval
    private let transport: Transport

    public init(
        baseURL: URL, model: String, apiKey: String?, extra: String = "",
        timeout: TimeInterval, transport: @escaping Transport = OpenAICompatibleTranslator.urlSessionTransport
    ) {
        self.baseURL = baseURL
        self.model = model
        self.apiKey = apiKey
        self.extra = extra
        self.timeout = timeout
        self.transport = transport
    }

    public func translate(_ request: TranslationRequest) async throws -> String {
        let messages = TranslationPromptBuilder.messages(for: request, extra: extra)
        return try await complete(messages: messages, maxTokens: min(request.text.count * 3 + 256, 8192))
    }

    /// A fixed tiny request for Settings' test button; returns the round trip
    /// time. It only checks that the service answers with a well-formed
    /// completion: a reply cut off by the small token limit (or spent on
    /// thinking) still proves the endpoint, key and model work.
    public func testConnection() async throws -> TimeInterval {
        let start = Date()
        _ = try await complete(
            messages: [ChatMessage(role: "user", content: "Reply with OK.")], maxTokens: 64, requireCompleteAnswer: false)
        return Date().timeIntervalSince(start)
    }

    /// api.openai.com has its own dialect: `max_completion_tokens` instead of
    /// `max_tokens`, and no `temperature` on its reasoning models.
    private var isDirectOpenAI: Bool {
        baseURL.host?.lowercased() == "api.openai.com"
    }

    /// OpenAI's reasoning families (gpt-5, o1, o3, o4): reasoning tokens count
    /// against the token limit, and sampling controls are rejected.
    private var isOpenAIReasoningModel: Bool {
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return name.hasPrefix("gpt-5")
            || ["o1", "o3", "o4"].contains { name == $0 || name.hasPrefix($0 + "-") }
    }

    /// Fields that switch a thinking model's reasoning off (or down). Translation
    /// needs none, and thinking tokens would otherwise eat the token limit and
    /// leave `content` empty. They are optional: if a service rejects them
    /// with a 400, the request is retried without.
    private var thinkingControls: [String: Any] {
        if isDirectOpenAI {
            return isOpenAIReasoningModel ? ["reasoning_effort": "low"] : [:]
        }
        if model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("glm-") {
            return ["thinking": ["type": "disabled"]]
        }
        return ["reasoning_effort": "none"]
    }

    @discardableResult
    private func complete(
        messages: [ChatMessage], maxTokens: Int, requireCompleteAnswer: Bool = true
    ) async throws -> String {
        let controls = thinkingControls
        do {
            return try await send(
                messages: messages, maxTokens: maxTokens, extras: controls, requireCompleteAnswer: requireCompleteAnswer)
        } catch TranslationError.http(400) where !controls.isEmpty {
            return try await send(
                messages: messages, maxTokens: maxTokens, extras: [:], requireCompleteAnswer: requireCompleteAnswer)
        }
    }

    /// The request as it goes on the wire — separate from `send` so tests can
    /// inspect it, and so `send` stays about the response.
    func makeRequest(messages: [ChatMessage], maxTokens: Int, extras: [String: Any]) throws -> URLRequest {
        // Refused here, not only in Settings: stored or imported settings,
        // and any future backend that builds on this client, can't bypass it.
        try EndpointSecurity.validate(baseURL)
        var request = URLRequest(url: baseURL.appendingPathComponent("chat/completions"))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        var body: [String: Any] = [
            "model": model,
            "stream": false,
            "messages": messages.map { ["role": $0.role, "content": $0.content] },
        ]
        if isDirectOpenAI {
            body["max_completion_tokens"] = isOpenAIReasoningModel ? 4096 : maxTokens
            if !isOpenAIReasoningModel { body["temperature"] = 0.2 }
        } else {
            body["max_tokens"] = maxTokens
            body["temperature"] = 0.2
        }
        body.merge(extras) { _, new in new }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private func send(messages: [ChatMessage], maxTokens: Int, extras: [String: Any], requireCompleteAnswer: Bool) async throws -> String {
        let request = try makeRequest(messages: messages, maxTokens: maxTokens, extras: extras)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .timedOut && !isPrivateNode {
            throw TranslationError.timeout
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError where Self.isUnreachable(error) && isPrivateNode {
            // A machine on this Mac's LAN / tailnet that does not answer is
            // almost always a shared node that is off, asleep or unreachable.
            throw TranslationError.nodeUnreachable(nodeAddress)
        } catch let error as URLError where error.code == .appTransportSecurityRequiresSecureConnection {
            // Should be unreachable (EndpointSecurity refuses first), but never a bare "Network error".
            throw TranslationError.insecureEndpoint
        } catch {
            throw TranslationError.network
        }
        guard let http = response as? HTTPURLResponse else { throw TranslationError.network }
        switch http.statusCode {
        case 200..<300: break
        // The only 3xx that reaches here is a redirect EndpointRedirectGuard refused.
        case 300..<400: throw TranslationError.insecureEndpoint
        case 401, 403: throw TranslationError.unauthorized
        default: throw TranslationError.http(http.statusCode)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choice = (object["choices"] as? [[String: Any]])?.first,
              let message = choice["message"] as? [String: Any]
        else { throw TranslationError.emptyResponse }
        // `content` is JSON null when reasoning used up the limit.
        let raw = (message["content"] as? String) ?? ""
        if !requireCompleteAnswer { return raw }
        // Cut off by the token limit: typically a thinking model whose
        // reasoning ate max_tokens. Even a non-empty answer is incomplete.
        if (choice["finish_reason"] as? String)?.lowercased() == "length" { throw TranslationError.truncated }
        let content = Self.strippingThinking(raw)
        if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw TranslationError.emptyResponse }
        return content
    }

    /// Not this Mac itself, but an address on the LAN or tailnet.
    private var isPrivateNode: Bool {
        guard let host = baseURL.host?.lowercased(), EndpointSecurity.isPrivateHost(host) else { return false }
        return !(host == "localhost" || host == "127.0.0.1" || host == "::1")
    }

    private var nodeAddress: String {
        let host = baseURL.host ?? ""
        return baseURL.port.map { "\(host):\($0)" } ?? host
    }

    private static func isUnreachable(_ error: URLError) -> Bool {
        switch error.code {
        case .timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .networkConnectionLost,
             .notConnectedToInternet, .internationalRoamingOff, .dataNotAllowed:
            return true
        default: return false
        }
    }

    /// Some servers inline a thinking model's reasoning as `<think>…</think>`
    /// (an unterminated block means the answer never started). When the chat
    /// template pre-fills `<think>`, only the closing tag appears: everything
    /// before it is reasoning.
    static func strippingThinking(_ text: String) -> String {
        guard text.range(of: "<think>", options: .caseInsensitive) != nil
            || text.range(of: "</think>", options: .caseInsensitive) != nil else { return text }
        var result = text
        while let open = result.range(of: "<think>", options: .caseInsensitive) {
            if let close = result.range(of: "</think>", options: .caseInsensitive, range: open.upperBound..<result.endIndex) {
                result.removeSubrange(open.lowerBound..<close.upperBound)
            } else {
                result.removeSubrange(open.lowerBound..<result.endIndex)
            }
        }
        while let close = result.range(of: "</think>", options: .caseInsensitive) {
            result.removeSubrange(result.startIndex..<close.upperBound)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// `TextTranslatorProvider` for the custom API backend: reads the live
/// settings and key on each translation.
public struct CustomAPITranslatorProvider: TextTranslatorProvider {
    private let settings: @Sendable () -> CustomAPISettings
    private let credentials: APICredentialStore
    private let transport: OpenAICompatibleTranslator.Transport

    public init(
        settings: @escaping @Sendable () -> CustomAPISettings = { CustomAPISettings.load() },
        credentials: APICredentialStore = KeychainAPICredentialStore(),
        transport: @escaping OpenAICompatibleTranslator.Transport = OpenAICompatibleTranslator.urlSessionTransport
    ) {
        self.settings = settings
        self.credentials = credentials
        self.transport = transport
    }

    public func makeTranslator() throws -> TextTranslator {
        let settings = settings()
        if settings.usesInsecureRemoteEndpoint { throw TranslationError.insecureEndpoint }
        guard settings.isConfigured(hasAPIKey: credentials.hasAPIKey), let base = settings.endpointBase else {
            throw TranslationError.notConfigured
        }
        return OpenAICompatibleTranslator(
            baseURL: base, model: settings.model.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey: credentials.apiKey(), extra: settings.extra,
            timeout: TimeInterval(settings.timeoutSeconds), transport: transport)
    }
}
