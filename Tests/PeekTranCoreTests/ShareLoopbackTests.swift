import Foundation
import Network
import Testing
@testable import PeekTranCore

/// A real listening socket on 127.0.0.1 (ephemeral port), a real
/// `URLSession`, and the app's own `OpenAICompatibleTranslator` as the client.
@Suite("Share node over loopback", .serialized)
struct ShareLoopbackTests {
    private struct Node {
        let server: ShareServer
        let service: ShareService
        let port: UInt16
        let token: String
        var base: URL { URL(string: "http://127.0.0.1:\(port)/v1")! }
    }

    private func startNode(
        gate: RequestGate = RequestGate(), parser: HTTPRequestParser = HTTPRequestParser(),
        handler: @escaping ShareChatHandler
    ) async throws -> Node {
        let registry = ShareClientRegistry(defaults: makeTestDefaults())
        let (_, token) = try #require(registry.create(name: "Test client"))
        let service = ShareService(registry: registry, gate: gate, handler: handler)
        let server = ShareServer(service: service, parser: parser)
        let port = try await server.start(port: 0, loopbackOnly: true)
        return Node(server: server, service: service, port: port, token: token)
    }

    private func call(_ url: URL, method: String = "GET", token: String?, body: Data? = nil) async throws -> (Int, Data) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 10
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as! HTTPURLResponse).statusCode, data)
    }

    @Test("the app's own Custom API client translates through the node")
    func clientEndToEnd() async throws {
        let seen = Captured2()
        let node = try await startNode { messages in
            seen.add(messages.map { "\($0.role):\($0.content)" }.joined(separator: " || "))
            return "你好，世界"
        }
        defer { node.server.stop() }

        let translator = OpenAICompatibleTranslator(
            baseURL: node.base, model: ShareService.modelID, apiKey: node.token, timeout: 10)
        let result = try await translator.translate(TranslationRequest(text: "Hello, world", sourceCode: "en", targetCode: "zh-CN"))
        #expect(result == "你好，世界")
        let received = try #require(seen.strings.first)
        #expect(received.contains("user:<text>Hello, world</text>"))
        #expect(received.contains("into Simplified Chinese"))
        // Settings' "Test" button works against a node too.
        _ = try await translator.testConnection()
    }

    @Test("health is open; models and completions are not")
    func endpoints() async throws {
        let node = try await startNode { _ in "ok" }
        defer { node.server.stop() }
        let health = try await call(URL(string: "http://127.0.0.1:\(node.port)/health")!, token: nil)
        #expect(health.0 == 200)
        #expect(try await call(node.base.appendingPathComponent("models"), token: nil).0 == 401)
        #expect(try await call(node.base.appendingPathComponent("models"), token: "ptk_wrong").0 == 401)
        let models = try await call(node.base.appendingPathComponent("models"), token: node.token)
        #expect(models.0 == 200)
        #expect(String(decoding: models.1, as: UTF8.self).contains(ShareService.modelID))
        let wrongToken = OpenAICompatibleTranslator(baseURL: node.base, model: "m", apiKey: "ptk_wrong", timeout: 10)
        await #expect(throws: TranslationError.unauthorized) {
            _ = try await wrongToken.translate(TranslationRequest(text: "a", sourceCode: nil, targetCode: "en"))
        }
    }

    @Test("an oversized body is refused with 413 before it is read")
    func bodyLimit() async throws {
        let node = try await startNode(parser: HTTPRequestParser(maxBodyBytes: 1024)) { _ in "ok" }
        defer { node.server.stop() }
        let big = Data(#"{"messages":[{"role":"user","content":""#.utf8) + Data(repeating: 0x61, count: 5000) + Data(#""}]}"#.utf8)
        let result = try await call(node.base.appendingPathComponent("chat/completions"), method: "POST", token: node.token, body: big)
        #expect(result.0 == 413)
        // The node still works afterwards.
        #expect(try await call(node.base.appendingPathComponent("models"), token: node.token).0 == 200)
    }

    @Test("concurrent clients are served one at a time and all answered")
    func concurrency() async throws {
        let overlap = Overlap()
        let node = try await startNode { messages in
            await overlap.enter()
            try? await Task.sleep(nanoseconds: 20_000_000)
            await overlap.leave()
            return "re:" + messages.last!.content
        }
        defer { node.server.stop() }
        let results = try await withThrowingTaskGroup(of: String.self) { group -> [String] in
            for index in 0..<6 {
                group.addTask {
                    let translator = OpenAICompatibleTranslator(baseURL: node.base, model: "m", apiKey: node.token, timeout: 20)
                    return try await translator.translate(TranslationRequest(text: "t\(index)", sourceCode: "en", targetCode: "fr"))
                }
            }
            var all: [String] = []
            for try await value in group { all.append(value) }
            return all.sorted()
        }
        #expect(results == (0..<6).map { "re:" + TranslationPromptBuilder.userPrompt("t\($0)", sourceCode: "en", targetCode: "fr") })
        #expect(await overlap.maxSeen == 1)
    }

    @Test("a client that connects and says nothing, or sends garbage, does not wedge the node")
    func misbehavingClients() async throws {
        let node = try await startNode { _ in "ok" }
        defer { node.server.stop() }
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: node.port)!, using: .tcp)
        let reply = Captured2()
        connection.stateUpdateHandler = { state in
            if case .ready = state {
                connection.send(content: Data("NOT HTTP AT ALL\r\n\r\n".utf8), completion: .contentProcessed { _ in })
                connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                    reply.add(String(decoding: data ?? Data(), as: UTF8.self))
                }
            }
        }
        connection.start(queue: .global())
        try await waitUntil { !reply.strings.isEmpty }
        connection.cancel()
        #expect(reply.strings.first?.hasPrefix("HTTP/1.1 400") == true)
        #expect(try await call(node.base.appendingPathComponent("models"), token: node.token).0 == 200)
    }

    @Test("a port already in use is reported clearly")
    func portInUse() async throws {
        let node = try await startNode { _ in "ok" }
        defer { node.server.stop() }
        let second = ShareServer(service: node.service)
        await #expect(throws: ShareServer.StartError.portInUse) {
            _ = try await second.start(port: node.port, loopbackOnly: true)
        }
    }

    @Test("a stopped node no longer answers")
    func stops() async throws {
        let node = try await startNode { _ in "ok" }
        node.server.stop()
        try await Task.sleep(nanoseconds: 100_000_000)
        await #expect(throws: URLError.self) {
            _ = try await call(node.base.appendingPathComponent("models"), token: node.token)
        }
    }
}

@MainActor
@Suite("Share node settings", .serialized)
struct ShareNodeTests {
    @Test("sharing is off by default and a fresh node does not listen")
    func offByDefault() {
        let node = ShareNode(defaults: makeTestDefaults(), loopbackOnly: true) { _ in "ok" }
        #expect(!node.isEnabled)
        #expect(node.state == .stopped)
        node.startIfEnabled()
        #expect(node.state == .stopped)
        #expect(node.connectionURLs().isEmpty)
    }

    @Test("turning it on starts the server, off stops it, and the choice persists")
    func toggle() async throws {
        let defaults = makeTestDefaults()
        let node = ShareNode(defaults: defaults, loopbackOnly: true) { _ in "ok" }
        node.setPort(Int.random(in: 50000...60000))
        node.setEnabled(true)
        try await waitUntilMain { node.isRunning }
        guard case .running(let port) = node.state else { Issue.record("not running"); return }
        #expect(port > 0)
        #expect(ShareSettings.load(from: defaults).isEnabled)

        // A new node (a relaunch) comes back up by itself.
        let relaunched = ShareNode(defaults: defaults, loopbackOnly: true) { _ in "ok" }
        node.setEnabled(false)
        #expect(node.state == .stopped)
        #expect(!ShareSettings.load(from: defaults).isEnabled)
        relaunched.stop()
    }

    @Test("clients are added with a token shown once, and revoked")
    func clients() throws {
        let node = ShareNode(defaults: makeTestDefaults(), loopbackOnly: true) { _ in "ok" }
        let created = try #require(node.addClient(named: "Laptop"))
        #expect(node.clients.map(\.name) == ["Laptop"])
        #expect(node.registry.authenticate(token: created.token) != nil)
        node.revoke(created.client)
        #expect(node.clients.isEmpty)
        #expect(node.registry.authenticate(token: created.token) == nil)
    }

    @Test("a pairing request shows up on the node, approving it adds a client, and switching off clears the rest")
    func pairingThroughNode() async throws {
        let node = ShareNode(defaults: makeTestDefaults(), loopbackOnly: true) { _ in "ok" }
        node.setPort(Int.random(in: 50000...60000))
        node.setEnabled(true)
        try await waitUntilMain { node.isRunning }
        guard case .running(let port) = node.state else { Issue.record("not running"); return }
        let url = URL(string: "http://127.0.0.1:\(port)")!

        let pairing = Task { try await PairingClient(pollInterval: 0.05, maxWait: 20).pair(node: url, deviceName: "Phone") { _ in } }
        try await waitUntilMain { !node.pairingRequests.isEmpty }
        let request = try #require(node.pairingRequests.first)
        #expect(request.name == "Phone")
        #expect(node.clients.isEmpty)               // nothing until approved
        node.approvePairing(request)
        let token = try await pairing.value
        #expect(node.pairingRequests.isEmpty)
        #expect(node.clients.map(\.name) == ["Phone"])
        #expect(node.registry.authenticate(token: token) != nil)

        // A second request is left hanging; switching sharing off drops it.
        let second = Task { try await PairingClient(pollInterval: 0.05, maxWait: 20).pair(node: url, deviceName: "Tablet") { _ in } }
        try await waitUntilMain { !node.pairingRequests.isEmpty }
        node.setEnabled(false)
        #expect(node.pairingRequests.isEmpty)
        second.cancel()
        _ = await second.result
        #expect(node.clients.map(\.name) == ["Phone"])
    }

    @Test("the port setting is validated and persisted")
    func port() {
        let defaults = makeTestDefaults()
        let node = ShareNode(defaults: defaults, loopbackOnly: true) { _ in "ok" }
        node.setPort(80) // privileged: ignored
        #expect(node.settings.port == ShareSettings.defaultPort)
        node.setPort(9000)
        #expect(ShareSettings.load(from: defaults).port == 9000)
    }

    @Test("an occupied port puts the node in a failed state with a message")
    func occupied() async throws {
        let first = ShareNode(defaults: makeTestDefaults(), loopbackOnly: true) { _ in "ok" }
        first.setPort(48123 + Int.random(in: 0...500))
        first.setEnabled(true)
        try await waitUntilMain { first.isRunning }
        let second = ShareNode(defaults: makeTestDefaults(), loopbackOnly: true) { _ in "ok" }
        second.setPort(Int(first.settings.port))
        second.setEnabled(true)
        try await waitUntilMain { if case .failed = second.state { return true } else { return false } }
        first.stop()
        second.stop()
    }
}

@Suite("Shared node as seen by a client")
struct NodeClientTests {
    @Test("a silent LAN node reads as 'can't reach', naming the address")
    func unreachable() async {
        let translator = OpenAICompatibleTranslator(
            baseURL: URL(string: "http://192.168.1.50:47821/v1")!, model: "m", apiKey: "t", timeout: 5,
            transport: { _ in throw URLError(.cannotConnectToHost) })
        do {
            _ = try await translator.translate(TranslationRequest(text: "a", sourceCode: nil, targetCode: "en"))
            Issue.record("should have thrown")
        } catch let error as TranslationError {
            #expect(error == .nodeUnreachable("192.168.1.50:47821"))
            #expect(error.message.contains("192.168.1.50:47821"))
        } catch { Issue.record("wrong error \(error)") }
    }

    @Test("a timeout on a LAN node is also 'can't reach'; on the internet it stays a timeout")
    func timeouts() async {
        func error(for url: String) async -> TranslationError? {
            let translator = OpenAICompatibleTranslator(
                baseURL: URL(string: url)!, model: "m", apiKey: "t", timeout: 5, transport: { _ in throw URLError(.timedOut) })
            do { _ = try await translator.translate(TranslationRequest(text: "a", sourceCode: nil, targetCode: "en")) } catch { return error as? TranslationError }
            return nil
        }
        #expect(await error(for: "http://100.64.1.2:8765/v1") == .nodeUnreachable("100.64.1.2:8765"))
        #expect(await error(for: "https://api.example.com/v1") == .timeout)
        #expect(await error(for: "http://localhost:11434/v1") == .timeout)
    }

    @Test("busy, too-long and not-ready answers have their own messages")
    func statusMessages() {
        #expect(TranslationError.http(429).message != TranslationError.http(500).message)
        #expect(TranslationError.http(503).message.contains("not ready"))
        #expect(TranslationError.http(413).message.contains("too long"))
    }

    @Test("the PeekTran node preset keeps no stray address and names the node's model")
    func preset() {
        var settings = CustomAPISettings()
        settings.apply(preset: .peekTranNode)
        #expect(settings.baseURL == "")
        #expect(settings.model == ShareService.modelID)
        settings.baseURL = "http://192.168.1.5:8765/v1"
        settings.apply(preset: .peekTranNode)
        #expect(settings.baseURL == "http://192.168.1.5:8765/v1")
        #expect(settings.isConfigured(hasAPIKey: true))
        #expect(!settings.isConfigured(hasAPIKey: false))
    }

    @Test("PeekTran's own prompt is recognised again on the node, and others are not")
    func promptRoundTrip() {
        let request = TranslationRequest(text: "Hello\nworld", sourceCode: "en", targetCode: "zh-CN")
        let job = TranslationPromptBuilder.parseTranslation(TranslationPromptBuilder.messages(for: request, extra: "Be formal."))
        #expect(job?.sourceName == "English")
        #expect(job?.targetName == "Simplified Chinese")
        #expect(job?.text == "Hello\nworld")
        let noSource = TranslationPromptBuilder.parseTranslation(
            TranslationPromptBuilder.messages(for: TranslationRequest(text: "x", sourceCode: nil, targetCode: "ja")))
        #expect(noSource?.sourceName == nil)
        #expect(noSource?.targetName == "Japanese")
        #expect(TranslationPromptBuilder.parseTranslation([ChatMessage(role: "user", content: "hi")]) == nil)
        #expect(TranslationPromptBuilder.parseTranslation([
            ChatMessage(role: "system", content: "Be nice."), ChatMessage(role: "user", content: "hi")]) == nil)
        #expect(HYMT3Language.from(englishName: "Simplified Chinese").isChinese)
        #expect(HYMT3Language.from(englishName: "Japanese").englishName == "Japanese")
        #expect(HYMT3Language.from(englishName: "Klingon").englishName == "Klingon")
    }
}
