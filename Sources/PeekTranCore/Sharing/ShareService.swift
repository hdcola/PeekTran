import Foundation
import os

/// Forwards a chat request to the model on this Mac and returns the reply text.
public typealias ShareChatHandler = @Sendable (_ messages: [ChatMessage]) async throws -> String

/// Like `ShareChatHandler`, but also reports the reply as it grows: `onPartial`
/// gets the whole text so far (not a delta), from any thread, in order. The
/// returned text is the final one. Cancelling the calling task must stop the model.
public typealias ShareStreamHandler = @Sendable (
    _ messages: [ChatMessage], _ onPartial: @escaping @Sendable (String) -> Void
) async throws -> String

/// What the node sends back: a whole response, or the head of a
/// `text/event-stream` answer followed by its body as it is produced. Dropping
/// (or cancelling the reader of) `chunks` cancels the model run behind it.
public enum ShareReply: Sendable {
    case whole(HTTPResponse)
    case stream(head: HTTPResponse, chunks: AsyncStream<Data>)
}

/// What the node did for one request — never what was in it. Counts and
/// names only: the text people translate is not logged or kept anywhere.
public struct ShareEvent: Equatable, Sendable, Identifiable {
    public let id = UUID()
    public var time: Date
    public var clientName: String?
    public var method: String
    public var path: String
    public var status: Int
    public var milliseconds: Int
    /// Characters of translated text received (0 when not a completion).
    public var inputCharacters: Int
}

/// The node's request logic: routing, authentication, limits, forwarding.
/// Independent of sockets (`ShareServer` feeds it), so it is unit-tested
/// directly.
public final class ShareService: @unchecked Sendable {
    /// The one model id the node advertises (requests may name any).
    public static let modelID = "peektran-hy-mt"

    public let registry: ShareClientRegistry
    public let gate: RequestGate
    public let pairing: PairingCoordinator
    private let handler: ShareChatHandler
    private let streamHandler: ShareStreamHandler?
    private let onEvent: (@Sendable (ShareEvent) -> Void)?
    private let lock = NSLock()
    private var failures = AuthFailureLimiter()
    private static let log = Logger(subsystem: "org.hdcola.peektran", category: "share")

    public init(
        registry: ShareClientRegistry, gate: RequestGate = RequestGate(), pairing: PairingCoordinator? = nil,
        handler: @escaping ShareChatHandler, streamHandler: ShareStreamHandler? = nil,
        onEvent: (@Sendable (ShareEvent) -> Void)? = nil
    ) {
        self.registry = registry
        self.gate = gate
        self.pairing = pairing ?? PairingCoordinator(registry: registry)
        self.handler = handler
        self.streamHandler = streamHandler
        self.onEvent = onEvent
    }

    /// What one request has learned about its client, filled in on the way.
    private final class Trace: @unchecked Sendable {
        var clientName: String?
        var inputCharacters = 0
    }

    /// Answers one parsed request from `source` (the peer's IP address) with a
    /// single response. A streaming request is answered in full (the events
    /// joined), for callers that cannot stream; `ShareServer` uses
    /// `respondStreaming`.
    public func respond(to request: HTTPRequest, from source: String) async -> HTTPResponse {
        switch await respondStreaming(to: request, from: source) {
        case .whole(let response):
            return response
        case .stream(var head, let chunks):
            var body = Data()
            for await chunk in chunks { body.append(chunk) }
            head.body = body
            return head
        }
    }

    /// Answers one parsed request, streaming the reply when the client asked
    /// for `"stream": true` and the node can.
    public func respondStreaming(to request: HTTPRequest, from source: String) async -> ShareReply {
        let start = Date()
        let trace = Trace()
        let reply = await route(request, from: source, trace: trace) { [self] status in
            report(request, status: status, clientName: trace.clientName, source: source, since: start, inputCharacters: trace.inputCharacters)
        }
        if case .whole(let response) = reply {
            report(request, status: response.status, clientName: trace.clientName, source: source, since: start, inputCharacters: trace.inputCharacters)
        }
        return reply
    }

    /// A connection that was refused before a request was read (public source,
    /// unparseable or oversized request).
    public func recordRefusal(status: Int, source: String, note: String) {
        let event = ShareEvent(time: Date(), clientName: nil, method: "-", path: note, status: status, milliseconds: 0, inputCharacters: 0)
        Self.log.notice("refused \(status, privacy: .public) \(note, privacy: .public) from \(source, privacy: .private)")
        onEvent?(event)
    }

    /// `streamEnded` is called with the final status once a streamed answer is
    /// over (a whole response is reported by the caller).
    private func route(
        _ request: HTTPRequest, from source: String, trace: Trace, streamEnded: @escaping @Sendable (Int) -> Void
    ) async -> ShareReply {
        // Defence in depth: the listener already drops these.
        guard EndpointSecurity.isAllowedSource(source) else {
            return .whole(.error(403, "This node only accepts connections from this Mac, the local network and Tailscale.", code: "forbidden_source"))
        }
        if request.method == "POST", request.path == "/v1/chat/completions" || request.path == "/chat/completions" {
            if let denied = authenticate(request, from: source, clientName: &trace.clientName) { return .whole(denied) }
            return await complete(request, trace: trace, streamEnded: streamEnded)
        }
        return .whole(routeOther(request, from: source, trace: trace))
    }

    private func routeOther(_ request: HTTPRequest, from source: String, trace: Trace) -> HTTPResponse {
        switch (request.method, request.path) {
        case ("GET", "/health"), ("HEAD", "/health"):
            return .json(200, ["status": "ok", "service": "peektran"])
        case ("GET", "/v1/models"), ("GET", "/models"):
            if let denied = authenticate(request, from: source, clientName: &trace.clientName) { return denied }
            return .json(200, [
                "object": "list",
                "data": [["id": Self.modelID, "object": "model", "created": 0, "owned_by": "peektran"]],
            ])
        case ("POST", "/pair/request"), ("POST", "/pair/reveal"), ("POST", "/pair/status"), ("POST", "/pair/cancel"):
            return pair(request, from: source)
        case (_, "/pair/request"), (_, "/pair/reveal"), (_, "/pair/status"), (_, "/pair/cancel"):
            return .error(405, "Method not allowed", code: "method_not_allowed")
        case (_, "/health"), (_, "/v1/models"), (_, "/models"), (_, "/v1/chat/completions"), (_, "/chat/completions"):
            return .error(405, "Method not allowed", code: "method_not_allowed")
        default:
            return .error(404, "Not found", code: "not_found")
        }
    }

    /// The pairing handshake (see `PairingCoordinator`). Open to anyone allowed
    /// to connect — that is the point — but it hands out nothing until the
    /// node's owner approves, and it is rate limited.
    private func pair(_ request: HTTPRequest, from source: String) -> HTTPResponse {
        guard let object = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any] else {
            return .error(400, "Expected a JSON body.", code: "invalid_request")
        }
        func data(_ key: String) -> Data? { (object[key] as? String).flatMap { Data(base64Encoded: $0) } }
        let id = object["id"] as? String ?? ""
        do {
            switch request.path {
            case "/pair/request":
                guard let name = object["name"] as? String, let commit = data("commit") else {
                    return .error(400, "Expected \"name\" and \"commit\".", code: "invalid_request")
                }
                let made = try pairing.request(name: name, commit: commit, source: source)
                return .json(202, ["id": made.id, "serverKey": made.serverKey.base64EncodedString(), "expiresIn": Int(made.expiresIn)])
            case "/pair/reveal":
                guard let key = data("key") else { return .error(400, "Expected \"id\" and \"key\".", code: "invalid_request") }
                try pairing.reveal(id: id, clientKey: key)
                return .json(200, ["state": "waiting"])
            case "/pair/status":
                guard let key = data("key") else { return .error(400, "Expected \"id\" and \"key\".", code: "invalid_request") }
                switch try pairing.status(id: id, clientKey: key) {
                case .waiting: return .json(200, ["state": "waiting"])
                case .approved(let sealed): return .json(200, ["state": "approved", "sealed": sealed.base64EncodedString()])
                case .denied: return .json(200, ["state": "denied"])
                case .expired: return .json(200, ["state": "expired"])
                }
            default:
                if let key = data("key") { pairing.cancel(id: id, clientKey: key) }
                return .json(200, ["state": "cancelled"])
            }
        } catch PairingError.tooMany {
            return .error(429, "Too many pairing requests; try again in a minute.", code: "pairing_busy", headers: ["Retry-After": "60"])
        } catch PairingError.notFound {
            return .error(404, "Unknown pairing request.", code: "pairing_unknown")
        } catch {
            return .error(400, "Invalid pairing request.", code: "invalid_request")
        }
    }

    /// nil when the bearer token is valid; otherwise the refusal to send.
    private func authenticate(_ request: HTTPRequest, from source: String, clientName: inout String?) -> HTTPResponse? {
        let blocked = lock.withLock { failures.isBlocked(source) }
        if blocked {
            return .error(429, "Too many wrong tokens from this address; try again in a minute.", code: "too_many_failures", headers: ["Retry-After": "60"])
        }
        guard let token = request.bearerToken, let client = registry.authenticate(token: token) else {
            lock.withLock { failures.recordFailure(source) }
            return .error(401, "Missing or invalid token. Paste the token the owner gave you into API Key.", code: "invalid_token",
                          headers: ["WWW-Authenticate": "Bearer"])
        }
        clientName = client.name
        return nil
    }

    private func complete(_ request: HTTPRequest, trace: Trace, streamEnded: @escaping @Sendable (Int) -> Void) async -> ShareReply {
        guard let object = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any],
              let rawMessages = object["messages"] as? [[String: Any]], !rawMessages.isEmpty
        else { return .whole(.error(400, "Expected a JSON body with a non-empty \"messages\" array.", code: "invalid_request")) }
        let wantsStream = object["stream"] as? Bool == true
        // A node without a streaming model path answers as nodes from before
        // streaming did; clients take that as the cue to ask without "stream".
        if wantsStream, streamHandler == nil {
            return .whole(.error(400, "Streaming is not supported; send \"stream\": false.", code: "stream_unsupported"))
        }
        var messages: [ChatMessage] = []
        for raw in rawMessages {
            guard let role = raw["role"] as? String, let text = Self.text(of: raw["content"]) else {
                return .whole(.error(400, "Each message needs a \"role\" and text \"content\".", code: "invalid_request"))
            }
            messages.append(ChatMessage(role: role, content: text))
        }
        trace.inputCharacters = messages.last { $0.role == "user" }?.content.count ?? 0

        do {
            try await gate.acquire()
        } catch RequestGate.GateError.queueFull {
            return .whole(.error(429, "The node is busy; try again shortly.", code: "node_busy", headers: ["Retry-After": "5"]))
        } catch RequestGate.GateError.waitedTooLong {
            return .whole(.error(503, "The node is busy; your request waited too long.", code: "node_busy", headers: ["Retry-After": "10"]))
        } catch {
            return .whole(.error(503, "Request cancelled", code: "cancelled"))
        }
        if wantsStream, let streamHandler {
            return await stream(messages, handler: streamHandler, streamEnded: streamEnded)
        }
        let reply: String
        do {
            reply = try await handler(messages)
        } catch {
            await gate.release()
            return .whole(Self.failure(for: error))
        }
        await gate.release()
        return .whole(.json(200, [
            "id": "chatcmpl-" + UUID().uuidString.prefix(12).lowercased(),
            "object": "chat.completion",
            "created": Int(Date().timeIntervalSince1970),
            "model": Self.modelID,
            "choices": [["index": 0, "message": ["role": "assistant", "content": reply], "finish_reason": "stop"]],
            "usage": ["prompt_tokens": 0, "completion_tokens": 0, "total_tokens": 0],
        ]))
    }

    private enum Update: Sendable {
        case partial(String)
        case final(String)
    }

    private enum StreamStart: Sendable {
        case failed(HTTPResponse)
        case streaming
    }

    /// Runs the model with the gate held and turns its growing text into
    /// OpenAI-style `chat.completion.chunk` events. The answer is a plain error
    /// response if the model fails before saying anything (so the status is
    /// honest); after that, a failure is an `error` event. The gate is released
    /// when the model run ends, and dropping the event stream (the client
    /// hung up) cancels the run.
    private func stream(
        _ messages: [ChatMessage], handler: @escaping ShareStreamHandler, streamEnded: @escaping @Sendable (Int) -> Void
    ) async -> ShareReply {
        let gate = gate
        let (updates, updateContinuation) = AsyncThrowingStream<Update, Error>.makeStream()
        let model = Task {
            do {
                let text = try await handler(messages) { updateContinuation.yield(.partial($0)) }
                updateContinuation.yield(.final(text))
                updateContinuation.finish()
            } catch {
                updateContinuation.finish(throwing: error)
            }
            await gate.release()
        }
        let (chunks, chunkContinuation) = AsyncStream<Data>.makeStream()
        let (starts, startContinuation) = AsyncStream<StreamStart>.makeStream()
        let id = "chatcmpl-" + UUID().uuidString.prefix(12).lowercased()
        let created = Int(Date().timeIntervalSince1970)

        func frame(_ delta: [String: Any], finish: String? = nil, extra: [String: Any] = [:]) -> Data {
            var object: [String: Any] = [
                "id": id, "object": "chat.completion.chunk", "created": created, "model": Self.modelID,
                "choices": [["index": 0, "delta": delta, "finish_reason": finish as Any? ?? NSNull()]],
            ]
            object.merge(extra) { _, new in new }
            let json = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
            return Data("data: ".utf8) + json + Data("\n\n".utf8)
        }

        let pump = Task {
            var started = false
            var sent = ""
            var final: String?
            func begin() {
                guard !started else { return }
                started = true
                startContinuation.yield(.streaming)
                chunkContinuation.yield(frame(["role": "assistant", "content": ""]))
            }
            func send(_ text: String) {
                guard text.hasPrefix(sent), text.count > sent.count else { return }
                let delta = String(text.dropFirst(sent.count))
                sent += delta
                chunkContinuation.yield(frame(["content": delta]))
            }
            do {
                for try await update in updates {
                    switch update {
                    case .partial(let text):
                        begin()
                        send(text)
                    case .final(let text):
                        begin()
                        send(text)
                        final = text
                    }
                }
                if Task.isCancelled {
                    streamEnded(499)
                } else if let final {
                    // Deltas can only append: when the final text is not what they
                    // spelled out, it travels whole in a PeekTran field.
                    let extra: [String: Any] = final == sent ? [:] : ["peektran": ["text": final]]
                    chunkContinuation.yield(frame([:], finish: "stop", extra: extra))
                    chunkContinuation.yield(Data("data: [DONE]\n\n".utf8))
                    streamEnded(200)
                } else {
                    startContinuation.yield(.failed(.error(500, "The model failed to answer.", code: "model_error")))
                    streamEnded(500)
                }
            } catch {
                if Task.isCancelled {
                    streamEnded(499)
                } else if started {
                    let failure = Self.failure(for: error)
                    let message = (try? JSONSerialization.jsonObject(with: failure.body) as? [String: Any])?["error"] ?? [:]
                    let body = (try? JSONSerialization.data(withJSONObject: ["error": message])) ?? Data("{}".utf8)
                    chunkContinuation.yield(Data("data: ".utf8) + body + Data("\n\n".utf8))
                    streamEnded(failure.status)
                } else {
                    let failure = Self.failure(for: error)
                    startContinuation.yield(.failed(failure))
                    streamEnded(failure.status)
                }
            }
            chunkContinuation.finish()
            startContinuation.finish()
        }
        chunkContinuation.onTermination = { _ in
            pump.cancel()
            model.cancel()
        }

        for await start in starts {
            switch start {
            case .failed(let response):
                return .whole(response)
            case .streaming:
                let head = HTTPResponse(status: 200, headers: [
                    "Content-Type": "text/event-stream; charset=utf-8", "Cache-Control": "no-cache",
                ])
                return .stream(head: head, chunks: chunks)
            }
        }
        // Not reached unless this request itself was cancelled while waiting.
        pump.cancel()
        model.cancel()
        return .whole(.error(503, "Request cancelled", code: "cancelled"))
    }

    static func failure(for error: Error) -> HTTPResponse {
        if let translation = error as? TranslationError {
            switch translation {
            case .modelNotDownloaded:
                return .error(503, "The model is not downloaded on the node yet.", code: "model_unavailable")
            case .localModel(let reason):
                return .error(500, reason, code: "model_error")
            default:
                return .error(500, translation.message, code: "model_error")
            }
        }
        return .error(500, "The model failed to answer.", code: "model_error")
    }

    /// `content` as plain text: a string, or an array of `{"type":"text","text":…}` parts.
    static func text(of content: Any?) -> String? {
        if let text = content as? String { return text }
        if let parts = content as? [[String: Any]] {
            let texts = parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
            return texts.isEmpty ? nil : texts.joined(separator: "\n")
        }
        return nil
    }

    private func report(_ request: HTTPRequest, status: Int, clientName: String?, source: String, since start: Date, inputCharacters: Int) {
        // The requester polls once a second while it waits; that is not news.
        if request.path == "/pair/status", status == 200 { return }
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        // Method, path, status, client label and timing — never headers or body.
        Self.log.notice("\(request.method, privacy: .public) \(request.path, privacy: .public) -> \(status, privacy: .public) client=\(clientName ?? "-", privacy: .public) \(ms, privacy: .public)ms from \(source, privacy: .private)")
        onEvent?(ShareEvent(
            time: Date(), clientName: clientName, method: request.method, path: request.path, status: status,
            milliseconds: ms, inputCharacters: inputCharacters))
    }
}
