import Foundation
import Network
import Testing
@testable import PeekTranCore

/// A server on 127.0.0.1 that answers every request to `/redirect/...` with a
/// 307 to `location`, and `/ok/...` with a chat completion.
private final class RedirectServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "redirect-server")
    private let lock = NSLock()
    private var _paths: [String] = []
    var requestedPaths: [String] { lock.withLock { _paths } }
    private(set) var port: UInt16 = 0

    init(location: String) throws {
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [self] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                let head = String(decoding: data ?? Data(), as: UTF8.self)
                let path = head.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                self.lock.withLock { self._paths.append(path) }
                let reply: String
                if path.hasPrefix("/ok") {
                    let body = #"{"choices":[{"message":{"content":"done"},"finish_reason":"stop"}]}"#
                    reply = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                } else {
                    reply = "HTTP/1.1 307 Temporary Redirect\r\nLocation: \(location)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                }
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }

    func start() async throws {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = NSLock()
            nonisolated(unsafe) var resumed = false
            listener.stateUpdateHandler = { state in
                guard case .ready = state else { return }
                once.withLock { if !resumed { resumed = true; continuation.resume() } }
            }
            listener.start(queue: queue)
        }
        port = listener.port?.rawValue ?? 0
    }

    func stop() { listener.cancel() }
}

@Suite("Redirects obey EndpointSecurity", .serialized)
struct RedirectSecurityTests {
    private let publicHTTP = "http://203.0.113.9:9/steal"

    @Test("custom API: a 307 to public http is not followed (text and token stay put)")
    func translatorRefusesRedirectToPublicHTTP() async throws {
        let server = try RedirectServer(location: publicHTTP)
        try await server.start()
        defer { server.stop() }
        let translator = OpenAICompatibleTranslator(
            baseURL: URL(string: "http://127.0.0.1:\(server.port)/redirect")!, model: "m", apiKey: "sk-fake", timeout: 3)
        await #expect(throws: TranslationError.insecureEndpoint) {
            _ = try await translator.translate(TranslationRequest(text: "secret", sourceCode: "en", targetCode: "zh-CN"))
        }
    }

    @Test("test connection goes through the same guard")
    func testConnectionRefusesRedirect() async throws {
        let server = try RedirectServer(location: publicHTTP)
        try await server.start()
        defer { server.stop() }
        let translator = OpenAICompatibleTranslator(
            baseURL: URL(string: "http://127.0.0.1:\(server.port)/redirect")!, model: "m", apiKey: "sk-fake", timeout: 3)
        await #expect(throws: TranslationError.insecureEndpoint) { _ = try await translator.testConnection() }
    }

    @Test("a redirect inside the allowed networks is still followed")
    func translatorFollowsPrivateRedirect() async throws {
        let server = try RedirectServer(location: "/ok/chat/completions")
        try await server.start()
        defer { server.stop() }
        let translator = OpenAICompatibleTranslator(
            baseURL: URL(string: "http://127.0.0.1:\(server.port)/redirect")!, model: "m", apiKey: nil, timeout: 3)
        let text = try await translator.translate(TranslationRequest(text: "hi", sourceCode: "en", targetCode: "zh-CN"))
        #expect(text == "done")
    }

    @Test("pairing: a redirect to public http is refused")
    func pairingRefusesRedirect() async throws {
        let server = try RedirectServer(location: publicHTTP)
        try await server.start()
        defer { server.stop() }
        let client = PairingClient(pollInterval: 0.05, maxWait: 3)
        await #expect(throws: PairingClient.Failure.failed) {
            _ = try await client.pair(node: URL(string: "http://127.0.0.1:\(server.port)")!, deviceName: "t") { _ in }
        }
    }

    @Test("the redirect rule itself: https and private http pass, public http and downgrades do not")
    func rule() {
        func allowed(_ s: String) -> Bool { EndpointSecurity.allowsRedirect(to: URL(string: s)!) }
        #expect(allowed("https://example.com/x"))
        #expect(allowed("http://192.168.1.2/x"))
        #expect(allowed("http://100.100.1.1:8080/x"))
        #expect(!allowed("http://example.com/x"))
        #expect(!allowed("http://203.0.113.9/x"))
        #expect(!allowed("ftp://192.168.1.2/x"))
    }
}
