import Foundation

// The request/response handling (thinking-model controls, `<think>` stripping,
// 400 retry, timeouts) is carried over from OmniVoice's
// `OpenAICompatiblePolisher`, with the polish prompt replaced by a
// translation prompt.

/// The "custom API" backend: one `chat/completions` request per piece of text.
/// `translate` waits for the whole answer; `translateStreaming` asks for server-sent
/// events (`"stream": true`) and reports the text as it grows, falling back to
/// the whole-answer request when the server cannot stream. The transports are
/// injectable so tests never touch the network.
public struct OpenAICompatibleTranslator: TextTranslator {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    /// A streaming request: the response head, then the body as it arrives
    /// (any chunking — SSE lines are reassembled by `SSEParser`).
    public typealias StreamTransport = @Sendable (URLRequest) async throws -> (AsyncThrowingStream<Data, Error>, URLResponse)

    public static let urlSessionTransport: Transport = { request in
        try await EndpointRedirectGuard.session.data(for: request)
    }

    /// Same session (and so the same `EndpointRedirectGuard`) as the buffered
    /// transport: a redirect the security rule refuses ends as a bare 3xx.
    public static let urlSessionStreamTransport: StreamTransport = { request in
        let (bytes, response) = try await EndpointRedirectGuard.session.bytes(for: request)
        let chunks = AsyncThrowingStream<Data, Error> { continuation in
            let reader = Task {
                do {
                    // One chunk per line: `SSEParser` needs nothing finer.
                    var line = Data()
                    for try await byte in bytes {
                        line.append(byte)
                        if byte == 0x0A {
                            continuation.yield(line)
                            line = Data()
                        }
                    }
                    if !line.isEmpty { continuation.yield(line) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            // Dropping the stream (cancel, early return) closes the connection.
            continuation.onTermination = { _ in reader.cancel() }
        }
        return (chunks, response)
    }

    public let baseURL: URL
    public let model: String
    public let apiKey: String?
    public let extra: String
    public let timeout: TimeInterval
    private let transport: Transport
    private let streamTransport: StreamTransport?
    private let streamSupport: StreamSupportMemory

    /// `streamTransport: nil` turns streaming off (`translateStreaming` then
    /// behaves like `translate`).
    public init(
        baseURL: URL, model: String, apiKey: String?, extra: String = "",
        timeout: TimeInterval, transport: @escaping Transport = OpenAICompatibleTranslator.urlSessionTransport,
        streamTransport: StreamTransport? = OpenAICompatibleTranslator.urlSessionStreamTransport,
        streamSupport: StreamSupportMemory = .shared
    ) {
        self.baseURL = baseURL
        self.model = model
        self.apiKey = apiKey
        self.extra = extra
        self.timeout = timeout
        self.transport = transport
        self.streamTransport = streamTransport
        self.streamSupport = streamSupport
    }

    public func translate(_ request: TranslationRequest) async throws -> String {
        let messages = promptMessages(for: request)
        return try await complete(messages: messages, maxTokens: Self.maxTokens(for: request))
    }

    private func promptMessages(for request: TranslationRequest) -> [ChatMessage] {
        TranslationPromptBuilder.messages(for: request, extra: extra, style: .init(model: model))
    }

    private static func maxTokens(for request: TranslationRequest) -> Int {
        min(request.text.count * 3 + 256, 8192)
    }

    public func translateStreaming(
        _ request: TranslationRequest, onPartial: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        let messages = promptMessages(for: request)
        let maxTokens = Self.maxTokens(for: request)
        let memoryKey = baseURL.absoluteString
        if streamTransport != nil, !streamSupport.isUnsupported(memoryKey) {
            do {
                return try await completeStreaming(messages: messages, maxTokens: maxTokens, onPartial: onPartial)
            } catch StreamFallback.unsupported {
                // Remembered, so the next piece (and the next translation) does not try again.
                streamSupport.markUnsupported(memoryKey)
            }
        }
        let text = try await complete(messages: messages, maxTokens: maxTokens)
        onPartial(text)
        return text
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
    func makeRequest(messages: [ChatMessage], maxTokens: Int, extras: [String: Any], stream: Bool = false) throws -> URLRequest {
        // Refused here, not only in Settings: stored or imported settings,
        // and any future backend that builds on this client, can't bypass it.
        try EndpointSecurity.validate(baseURL)
        var request = URLRequest(url: baseURL.appendingPathComponent("chat/completions"))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if stream { request.setValue("text/event-stream", forHTTPHeaderField: "Accept") }
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        var body: [String: Any] = [
            "model": model,
            "stream": stream,
            "messages": messages.map { ["role": $0.role, "content": $0.wireContent] },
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
        try await sendDetailed(messages: messages, maxTokens: maxTokens, extras: extras, requireCompleteAnswer: requireCompleteAnswer).text
    }

    private func sendDetailed(messages: [ChatMessage], maxTokens: Int, extras: [String: Any], requireCompleteAnswer: Bool) async throws -> ChatCompletion {
        let request = try makeRequest(messages: messages, maxTokens: maxTokens, extras: extras)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport(request)
        } catch {
            throw mapTransportError(error)
        }
        guard let http = response as? HTTPURLResponse else { throw TranslationError.network }
        try Self.checkStatus(http.statusCode)
        let text = try Self.parseCompletion(data, requireCompleteAnswer: requireCompleteAnswer)
        return ChatCompletion(text: text, usage: TokenUsage.parse(data))
    }

    /// One whole-answer chat request (thinking controls tried first, then without, as for translation), with the
    /// token usage the service reported. Used by the page analysis and the vision test; messages may carry pictures.
    public func chat(messages: [ChatMessage], maxTokens: Int, requireCompleteAnswer: Bool = true) async throws -> ChatCompletion {
        let controls = thinkingControls
        do {
            return try await sendDetailed(messages: messages, maxTokens: maxTokens, extras: controls, requireCompleteAnswer: requireCompleteAnswer)
        } catch TranslationError.http(400) where !controls.isEmpty {
            return try await sendDetailed(messages: messages, maxTokens: maxTokens, extras: [:], requireCompleteAnswer: requireCompleteAnswer)
        }
    }

    /// Turns whatever a transport threw into what callers see. The same rules
    /// for buffered and streaming requests.
    private func mapTransportError(_ error: Error) -> Error {
        if error is CancellationError { return CancellationError() }
        if let translation = error as? TranslationError { return translation }
        if let error = error as? URLError {
            if error.code == .timedOut, !isPrivateNode { return TranslationError.timeout }
            if error.code == .cancelled { return CancellationError() }
            // A machine on this Mac's LAN / tailnet that does not answer is
            // almost always a shared node that is off, asleep or unreachable.
            if Self.isUnreachable(error), isPrivateNode { return TranslationError.nodeUnreachable(nodeAddress) }
            // Should be unreachable (EndpointSecurity refuses first), but never a bare "Network error".
            if error.code == .appTransportSecurityRequiresSecureConnection { return TranslationError.insecureEndpoint }
        }
        return TranslationError.network
    }

    private static func checkStatus(_ status: Int) throws {
        switch status {
        case 200..<300: return
        // The only 3xx that reaches here is a redirect EndpointRedirectGuard refused.
        case 300..<400: throw TranslationError.insecureEndpoint
        case 401, 403: throw TranslationError.unauthorized
        default: throw TranslationError.http(status)
        }
    }

    private static func parseCompletion(_ data: Data, requireCompleteAnswer: Bool) throws -> String {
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
        let content = strippingThinking(raw)
        if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw TranslationError.emptyResponse }
        return content
    }

    // MARK: - Streaming

    private enum StreamFallback: Error { case unsupported }

    /// Statuses that mean "this server does not do what the streaming request
    /// asked" rather than a real failure: the whole-answer request is tried.
    private static let streamRefusalStatuses: Set<Int> = [400, 406, 501]

    private func completeStreaming(
        messages: [ChatMessage], maxTokens: Int, onPartial: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        let controls = thinkingControls
        do {
            do {
                return try await streamOnce(messages: messages, maxTokens: maxTokens, extras: controls, onPartial: onPartial)
            } catch TranslationError.http(400) where !controls.isEmpty {
                // Same as the buffered path: the thinking controls may be what the server rejects.
                return try await streamOnce(messages: messages, maxTokens: maxTokens, extras: [:], onPartial: onPartial)
            }
        } catch TranslationError.http(let status) where Self.streamRefusalStatuses.contains(status) {
            throw StreamFallback.unsupported
        }
    }

    private func streamOnce(
        messages: [ChatMessage], maxTokens: Int, extras: [String: Any], onPartial: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        guard let streamTransport else { throw StreamFallback.unsupported }
        let request = try makeRequest(messages: messages, maxTokens: maxTokens, extras: extras, stream: true)
        let chunks: AsyncThrowingStream<Data, Error>
        let response: URLResponse
        do {
            (chunks, response) = try await streamTransport(request)
        } catch {
            throw mapTransportError(error)
        }
        guard let http = response as? HTTPURLResponse else { throw TranslationError.network }
        if http.statusCode == 400 {
            // A node from before streaming says so in its error body: no point retrying.
            var body = Data()
            do {
                for try await chunk in chunks where body.count < 16 * 1024 { body.append(chunk) }
            } catch {}
            if Self.errorCode(in: body) == "stream_unsupported" { throw StreamFallback.unsupported }
            throw TranslationError.http(400)
        }
        try Self.checkStatus(http.statusCode)
        let isJSON = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased().contains("json")
        let clock = ActivityClock()
        do {
            return try await Self.withIdleTimeout(timeout, clock: clock) {
                try await Self.consume(chunks, isJSON: isJSON, clock: clock, onPartial: onPartial)
            }
        } catch {
            throw mapTransportError(error)
        }
    }

    private static func errorCode(in body: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let error = object["error"] as? [String: Any] else { return nil }
        return error["code"] as? String
    }

    /// Reads one streamed answer to its end and returns the final text.
    private static func consume(
        _ chunks: AsyncThrowingStream<Data, Error>, isJSON: Bool, clock: ActivityClock,
        onPartial: @Sendable (String) -> Void
    ) async throws -> String {
        var parser = SSEParser()
        var raw = ""
        var shown = ""
        var sawEvent = false
        var sawDone = false
        var finishReason: String?
        var finalOverride: String?
        // Kept only until the first event: a server that ignored "stream":
        // true answers with one plain JSON body instead.
        var firstBytes = Data()

        func handle(_ event: String) throws {
            let trimmed = event.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == "[DONE]" {
                sawDone = true
                return
            }
            guard let object = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) as? [String: Any] else { return }
            if object["error"] != nil { throw TranslationError.http(500) }
            sawEvent = true
            if let choice = (object["choices"] as? [[String: Any]])?.first {
                if let content = (choice["delta"] as? [String: Any])?["content"] as? String { raw += content }
                if let reason = choice["finish_reason"] as? String { finishReason = reason.lowercased() }
            }
            // A PeekTran node sends the exact final text when the deltas alone cannot spell it.
            if let text = (object["peektran"] as? [String: Any])?["text"] as? String { finalOverride = text }
            let display = streamingDisplay(raw)
            if display != shown, !display.isEmpty {
                shown = display
                onPartial(display)
            }
        }

        for try await chunk in chunks {
            try Task.checkCancellation()
            clock.touch()
            if !sawEvent, firstBytes.count < 256 * 1024 { firstBytes.append(chunk) }
            if isJSON { continue }
            for event in parser.feed(chunk) { try handle(event) }
            // Nothing follows [DONE]; some servers keep the connection open anyway.
            if sawDone { break }
        }
        try Task.checkCancellation()
        if !isJSON { for event in parser.finish() { try handle(event) } }

        if !sawEvent {
            // Not an event stream after all: an ordinary completion.
            let text = try parseCompletion(firstBytes, requireCompleteAnswer: true)
            onPartial(text)
            return text
        }
        // Neither [DONE] nor a finish reason: the connection was cut mid-answer.
        guard sawDone || finishReason != nil else { throw TranslationError.network }
        if finishReason == "length" { throw TranslationError.truncated }
        let content = finalOverride ?? strippingThinking(raw)
        if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw TranslationError.emptyResponse }
        if content != shown { onPartial(content) }
        return content
    }

    /// What the panel shows for the raw text received so far: reasoning
    /// removed, and a tag that is still being spelled out (`<thi`) held back
    /// so it never shows.
    static func streamingDisplay(_ raw: String) -> String {
        var text = raw
        for tag in ["<think>", "</think>"] {
            for length in stride(from: tag.count - 1, through: 1, by: -1) where text.lowercased().hasSuffix(tag.prefix(length)) {
                text.removeLast(length)
                break
            }
        }
        return strippingThinking(text)
    }

    /// Fails with `URLError(.timedOut)` when `clock` has not been touched for
    /// `timeout` seconds — what URLSession's own idle timeout does, enforced
    /// here too so it holds for any transport and a stalled stream.
    private static func withIdleTimeout<T: Sendable>(
        _ timeout: TimeInterval, clock: ActivityClock, _ body: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        clock.touch()
        return try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { try await body() }
            group.addTask {
                while true {
                    let idle = clock.secondsSinceTouch()
                    if idle >= timeout { throw URLError(.timedOut) }
                    try await Task.sleep(nanoseconds: UInt64(max(timeout - idle, 0.01) * 1_000_000_000))
                }
            }
            defer { group.cancelAll() }
            while let result = try await group.next() {
                if let result { return result }
            }
            throw CancellationError()
        }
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
    private let streamTransport: OpenAICompatibleTranslator.StreamTransport?

    public init(
        settings: @escaping @Sendable () -> CustomAPISettings = { CustomAPISettings.load() },
        credentials: APICredentialStore = KeychainAPICredentialStore(),
        transport: @escaping OpenAICompatibleTranslator.Transport = OpenAICompatibleTranslator.urlSessionTransport,
        streamTransport: OpenAICompatibleTranslator.StreamTransport? = OpenAICompatibleTranslator.urlSessionStreamTransport
    ) {
        self.settings = settings
        self.credentials = credentials
        self.transport = transport
        self.streamTransport = streamTransport
    }

    public func makeTranslator() throws -> TextTranslator {
        let settings = settings()
        if settings.usesInsecureRemoteEndpoint { throw TranslationError.insecureEndpoint }
        guard settings.isConfigured(hasAPIKey: credentials.hasAPIKey), let base = settings.endpointBase else {
            throw TranslationError.notConfigured
        }
        let key = try credentials.apiKey(for: settings)
        return OpenAICompatibleTranslator(
            baseURL: base, model: settings.model.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey: key.key, extra: settings.extra, timeout: TimeInterval(settings.timeoutSeconds),
            transport: OpenAICompatibleTranslator.transport(transport, keyWithheld: key.withheld),
            streamTransport: streamTransport.map { OpenAICompatibleTranslator.streamTransport($0, keyWithheld: key.withheld) })
    }
}

/// When the last attempt at streaming was answered. Shared by the pieces of a
/// translation (each piece is a request).
final class ActivityClock: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date()
    func touch() { lock.withLock { last = Date() } }
    func secondsSinceTouch() -> TimeInterval { lock.withLock { Date().timeIntervalSince(last) } }
}

/// Servers (by base URL) that turned out not to stream, remembered for a few
/// minutes so a node from before streaming is asked once, not on every
/// paragraph.
public final class StreamSupportMemory: @unchecked Sendable {
    public static let shared = StreamSupportMemory()
    private let lock = NSLock()
    private var unsupported: [String: Date] = [:]
    private let lifetime: TimeInterval

    public init(lifetime: TimeInterval = 600) { self.lifetime = lifetime }

    func isUnsupported(_ key: String) -> Bool {
        lock.withLock {
            guard let since = unsupported[key] else { return false }
            if Date().timeIntervalSince(since) < lifetime { return true }
            unsupported[key] = nil
            return false
        }
    }

    func markUnsupported(_ key: String) { lock.withLock { unsupported[key] = Date() } }
}


/// The answer of one chat request, and what the service said it cost.
public struct ChatCompletion: Equatable, Sendable {
    public var text: String
    public var usage: TokenUsage?
}

/// `usage` of a chat completion.
public struct TokenUsage: Equatable, Sendable {
    public var promptTokens: Int
    public var completionTokens: Int
    public var totalTokens: Int { promptTokens + completionTokens }

    public init(promptTokens: Int, completionTokens: Int) {
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
    }

    public static func + (a: TokenUsage, b: TokenUsage) -> TokenUsage {
        TokenUsage(promptTokens: a.promptTokens + b.promptTokens, completionTokens: a.completionTokens + b.completionTokens)
    }

    static func parse(_ data: Data) -> TokenUsage? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let usage = object["usage"] as? [String: Any],
              let prompt = usage["prompt_tokens"] as? Int, let completion = usage["completion_tokens"] as? Int else { return nil }
        return TokenUsage(promptTokens: prompt, completionTokens: completion)
    }
}

extension OpenAICompatibleTranslator {
    /// When the saved key was left out of a request, a refusal is about
    /// Keychain access, not about the key being wrong.
    static func transport(_ base: @escaping Transport, keyWithheld: Bool) -> Transport {
        guard keyWithheld else { return base }
        return { request in
            let answer = try await base(request)
            try throwIfRefused(answer.1)
            return answer
        }
    }

    static func streamTransport(_ base: @escaping StreamTransport, keyWithheld: Bool) -> StreamTransport {
        guard keyWithheld else { return base }
        return { request in
            let answer = try await base(request)
            try throwIfRefused(answer.1)
            return answer
        }
    }

    private static func throwIfRefused(_ response: URLResponse) throws {
        let status = (response as? HTTPURLResponse)?.statusCode
        if status == 401 || status == 403 { throw TranslationError.keyAccessDenied }
    }
}
