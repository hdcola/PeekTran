import Foundation
import os

/// Forwards a chat request to the model on this Mac and returns the reply text.
public typealias ShareChatHandler = @Sendable (_ messages: [ChatMessage]) async throws -> String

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
    private let onEvent: (@Sendable (ShareEvent) -> Void)?
    private let lock = NSLock()
    private var failures = AuthFailureLimiter()
    private static let log = Logger(subsystem: "org.hdcola.peektran", category: "share")

    public init(
        registry: ShareClientRegistry, gate: RequestGate = RequestGate(), pairing: PairingCoordinator? = nil,
        handler: @escaping ShareChatHandler, onEvent: (@Sendable (ShareEvent) -> Void)? = nil
    ) {
        self.registry = registry
        self.gate = gate
        self.pairing = pairing ?? PairingCoordinator(registry: registry)
        self.handler = handler
        self.onEvent = onEvent
    }

    /// Answers one parsed request from `source` (the peer's IP address).
    public func respond(to request: HTTPRequest, from source: String) async -> HTTPResponse {
        let start = Date()
        var clientName: String?
        var inputCharacters = 0
        let response = await route(request, from: source, clientName: &clientName, inputCharacters: &inputCharacters)
        report(request, status: response.status, clientName: clientName, source: source, since: start, inputCharacters: inputCharacters)
        return response
    }

    /// A connection that was refused before a request was read (public source,
    /// unparseable or oversized request).
    public func recordRefusal(status: Int, source: String, note: String) {
        let event = ShareEvent(time: Date(), clientName: nil, method: "-", path: note, status: status, milliseconds: 0, inputCharacters: 0)
        Self.log.notice("refused \(status, privacy: .public) \(note, privacy: .public) from \(source, privacy: .private)")
        onEvent?(event)
    }

    private func route(_ request: HTTPRequest, from source: String, clientName: inout String?, inputCharacters: inout Int) async -> HTTPResponse {
        // Defence in depth: the listener already drops these.
        guard EndpointSecurity.isAllowedSource(source) else {
            return .error(403, "This node only accepts connections from this Mac, the local network and Tailscale.", code: "forbidden_source")
        }
        switch (request.method, request.path) {
        case ("GET", "/health"), ("HEAD", "/health"):
            return .json(200, ["status": "ok", "service": "peektran"])
        case ("GET", "/v1/models"), ("GET", "/models"):
            if let denied = authenticate(request, from: source, clientName: &clientName) { return denied }
            return .json(200, [
                "object": "list",
                "data": [["id": Self.modelID, "object": "model", "created": 0, "owned_by": "peektran"]],
            ])
        case ("POST", "/v1/chat/completions"), ("POST", "/chat/completions"):
            if let denied = authenticate(request, from: source, clientName: &clientName) { return denied }
            return await complete(request, inputCharacters: &inputCharacters)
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

    private func complete(_ request: HTTPRequest, inputCharacters: inout Int) async -> HTTPResponse {
        guard let object = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any],
              let rawMessages = object["messages"] as? [[String: Any]], !rawMessages.isEmpty
        else { return .error(400, "Expected a JSON body with a non-empty \"messages\" array.", code: "invalid_request") }
        if object["stream"] as? Bool == true {
            return .error(400, "Streaming is not supported; send \"stream\": false.", code: "stream_unsupported")
        }
        var messages: [ChatMessage] = []
        for raw in rawMessages {
            guard let role = raw["role"] as? String, let text = Self.text(of: raw["content"]) else {
                return .error(400, "Each message needs a \"role\" and text \"content\".", code: "invalid_request")
            }
            messages.append(ChatMessage(role: role, content: text))
        }
        inputCharacters = messages.last { $0.role == "user" }?.content.count ?? 0

        do {
            try await gate.acquire()
        } catch RequestGate.GateError.queueFull {
            return .error(429, "The node is busy; try again shortly.", code: "node_busy", headers: ["Retry-After": "5"])
        } catch RequestGate.GateError.waitedTooLong {
            return .error(503, "The node is busy; your request waited too long.", code: "node_busy", headers: ["Retry-After": "10"])
        } catch {
            return .error(503, "Request cancelled", code: "cancelled")
        }
        let reply: String
        do {
            reply = try await handler(messages)
        } catch {
            await gate.release()
            return Self.failure(for: error)
        }
        await gate.release()
        return .json(200, [
            "id": "chatcmpl-" + UUID().uuidString.prefix(12).lowercased(),
            "object": "chat.completion",
            "created": Int(Date().timeIntervalSince1970),
            "model": Self.modelID,
            "choices": [["index": 0, "message": ["role": "assistant", "content": reply], "finish_reason": "stop"]],
            "usage": ["prompt_tokens": 0, "completion_tokens": 0, "total_tokens": 0],
        ])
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
