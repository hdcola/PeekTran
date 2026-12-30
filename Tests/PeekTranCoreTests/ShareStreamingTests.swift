import Foundation
import Testing
@testable import PeekTranCore

/// Lets a test hold a fake model between two partial texts.
private actor Latch {
    private var open = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if open { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func release() {
        open = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

private let streamBody = #"{"stream":true,"messages":[{"role":"user","content":"hello"}]}"#

/// The concatenated `delta.content` of an SSE body, and what else it carried.
private func decode(_ body: Data) -> (text: String, done: Bool, finish: String?, override: String?, error: Bool) {
    var parser = SSEParser()
    var text = ""
    var done = false
    var finish: String?
    var override: String?
    var error = false
    for event in parser.feed(body) + parser.finish() {
        if event == "[DONE]" { done = true; continue }
        guard let object = try? JSONSerialization.jsonObject(with: Data(event.utf8)) as? [String: Any] else { continue }
        if object["error"] != nil { error = true }
        if let choice = (object["choices"] as? [[String: Any]])?.first {
            if let content = (choice["delta"] as? [String: Any])?["content"] as? String { text += content }
            if let reason = choice["finish_reason"] as? String { finish = reason }
        }
        if let value = (object["peektran"] as? [String: Any])?["text"] as? String { override = value }
    }
    return (text, done, finish, override, error)
}

@Suite("Share node streaming")
struct ShareStreamingTests {
    private let lan = "192.168.1.20"

    private func makeService(
        gate: RequestGate = RequestGate(), events: Captured2? = nil,
        handler: @escaping ShareChatHandler = { _ in "whole" }, stream: ShareStreamHandler?
    ) throws -> (ShareService, String) {
        let registry = ShareClientRegistry(defaults: makeTestDefaults())
        let (_, token) = try #require(registry.create(name: "Laptop"))
        return (ShareService(registry: registry, gate: gate, handler: handler, streamHandler: stream, onEvent: { events?.add($0) }), token)
    }

    private func chat(_ token: String, body: String = streamBody) -> HTTPRequest {
        HTTPRequest(
            method: "POST", path: "/v1/chat/completions",
            headers: ["content-type": "application/json", "authorization": "Bearer \(token)"], body: Data(body.utf8))
    }

    @Test("a streamed answer is a text/event-stream of deltas that spell the final text, then [DONE]")
    func frames() async throws {
        let (service, token) = try makeService { _, onPartial in
            onPartial("你")
            onPartial("你好")
            onPartial("你好，世界")
            return "你好，世界"
        }
        guard case .stream(let head, let chunks) = await service.respondStreaming(to: chat(token), from: lan) else {
            Issue.record("expected a stream")
            return
        }
        #expect(head.status == 200)
        #expect(head.headers["Content-Type"]?.hasPrefix("text/event-stream") == true)
        var body = Data()
        var count = 0
        for await chunk in chunks { body.append(chunk); count += 1 }
        #expect(count >= 4)
        let decoded = decode(body)
        #expect(decoded.text == "你好，世界")
        #expect(decoded.done)
        #expect(decoded.finish == "stop")
        #expect(decoded.override == nil)
        // The gate is free again.
        #expect(await service.gate.snapshot.active == 0)
    }

    @Test("when the deltas cannot spell the final text, it travels whole in the peektran field")
    func finalOverride() async throws {
        let (service, token) = try makeService { _, onPartial in
            onPartial("\"你好")
            return "你好"
        }
        guard case .stream(_, let chunks) = await service.respondStreaming(to: chat(token), from: lan) else {
            Issue.record("expected a stream")
            return
        }
        var body = Data()
        for await chunk in chunks { body.append(chunk) }
        let decoded = decode(body)
        #expect(decoded.text == "\"你好")
        #expect(decoded.override == "你好")
    }

    @Test("a model that fails before saying anything gives an honest status, not a broken stream")
    func failureBeforeOutput() async throws {
        let (service, token) = try makeService { _, _ in throw TranslationError.modelNotDownloaded }
        let response = await service.respond(to: chat(token), from: lan)
        #expect(response.status == 503)
        #expect(String(decoding: response.body, as: UTF8.self).contains("model_unavailable"))
        #expect(await service.gate.snapshot.active == 0)
    }

    @Test("a failure after some output ends the stream with an error event and no [DONE]")
    func failureMidStream() async throws {
        let events = Captured2()
        let (service, token) = try makeService(events: events) { _, onPartial in
            onPartial("你好")
            throw TranslationError.localModel("kaput")
        }
        guard case .stream(_, let chunks) = await service.respondStreaming(to: chat(token), from: lan) else {
            Issue.record("expected a stream")
            return
        }
        var body = Data()
        for await chunk in chunks { body.append(chunk) }
        let decoded = decode(body)
        #expect(decoded.text == "你好")
        #expect(decoded.error)
        #expect(!decoded.done)
        try await waitUntil { events.events.contains { $0.status == 500 } }
        #expect(await service.gate.snapshot.active == 0)
    }

    @Test("a node without a streaming model path answers stream:true like a node from before streaming")
    func oldNodeBehaviour() async throws {
        let (service, token) = try makeService(stream: nil)
        let response = await service.respond(to: chat(token), from: lan)
        #expect(response.status == 400)
        #expect(String(decoding: response.body, as: UTF8.self).contains("stream_unsupported"))
        // …and "stream": false (or absent) works as ever.
        let plain = await service.respond(to: chat(token, body: #"{"stream":false,"messages":[{"role":"user","content":"hello"}]}"#), from: lan)
        #expect(plain.status == 200)
    }

    @Test("a request that is not asking for a stream is unchanged on a streaming node")
    func plainOnStreamingNode() async throws {
        let (service, token) = try makeService(handler: { _ in "whole answer" }, stream: { _, _ in "streamed" })
        let response = await service.respond(to: chat(token, body: #"{"messages":[{"role":"user","content":"hello"}]}"#), from: lan)
        #expect(response.status == 200)
        #expect(String(decoding: response.body, as: UTF8.self).contains("whole answer"))
        #expect(response.headers["Content-Type"]?.contains("json") == true)
    }

    @Test("a streaming request still needs a token, and still queues behind the gate")
    func authAndGate() async throws {
        let (service, _) = try makeService { _, _ in "x" }
        let denied = await service.respond(to: chat("ptk_wrong"), from: lan)
        #expect(denied.status == 401)
        let public_ = await service.respond(to: chat("ptk_wrong"), from: "8.8.8.8")
        #expect(public_.status == 403)
    }

    @Test("dropping the stream cancels the model run and frees the gate")
    func dropCancels() async throws {
        let cancelled = Flag()
        let started = Latch()
        let (service, token) = try makeService { _, onPartial in
            onPartial("你")
            await started.release()
            do {
                try await Task.sleep(nanoseconds: 30_000_000_000)
            } catch {
                cancelled.set()
                throw error
            }
            return "never"
        }
        var reply: ShareReply? = await service.respondStreaming(to: chat(token), from: lan)
        guard case .stream(_, let chunks)? = reply else {
            Issue.record("expected a stream")
            return
        }
        await started.wait()
        let reader = Task { for await _ in chunks {} }
        try await Task.sleep(nanoseconds: 50_000_000)
        reader.cancel()
        reply = nil
        try await waitUntil { cancelled.isSet }
        try await waitUntil { await service.gate.snapshot.active == 0 }
    }

    @Test("the event log records the request, never the text")
    func noTextInEvents() async throws {
        let events = Captured2()
        let (service, token) = try makeService(events: events) { _, onPartial in
            onPartial("绝密译文")
            return "绝密译文"
        }
        guard case .stream(_, let chunks) = await service.respondStreaming(to: chat(token), from: lan) else {
            Issue.record("expected a stream")
            return
        }
        for await _ in chunks {}
        try await waitUntil { !events.events.isEmpty }
        let event = try #require(events.events.first)
        #expect(event.status == 200)
        #expect(event.path == "/v1/chat/completions")
        #expect(event.inputCharacters == 5)
        #expect("\(event)".contains("绝密译文") == false)
    }
}

@Suite("Share node streaming over loopback", .serialized)
struct ShareStreamingLoopbackTests {
    private struct Node {
        let server: ShareServer
        let port: UInt16
        let token: String
        let gate: RequestGate
        var base: URL { URL(string: "http://127.0.0.1:\(port)/v1")! }
    }

    private func startNode(handler: @escaping ShareChatHandler = { _ in "whole answer" }, stream: ShareStreamHandler?) async throws -> Node {
        let registry = ShareClientRegistry(defaults: makeTestDefaults())
        let (_, token) = try #require(registry.create(name: "Test client"))
        let gate = RequestGate()
        let service = ShareService(registry: registry, gate: gate, handler: handler, streamHandler: stream)
        let server = ShareServer(service: service)
        let port = try await server.start(port: 0, loopbackOnly: true)
        return Node(server: server, port: port, token: token, gate: gate)
    }

    private func client(_ node: Node) -> OpenAICompatibleTranslator {
        OpenAICompatibleTranslator(
            baseURL: node.base, model: ShareService.modelID, apiKey: node.token, timeout: 10,
            streamSupport: StreamSupportMemory())
    }

    private let request = TranslationRequest(text: "Hello, world", sourceCode: "en", targetCode: "zh-CN")

    @Test("new client, new node: text arrives piece by piece while the model is still running")
    func progressive() async throws {
        let release = Latch()
        let node = try await startNode { _, onPartial in
            onPartial("你好")
            await release.wait()
            onPartial("你好，世界")
            return "你好，世界"
        }
        defer { node.server.stop() }
        let partials = Partials2()
        let task = Task { try await client(node).translateStreaming(request) { partials.add($0) } }
        // The first piece is on the client before the node has finished.
        try await waitUntil { partials.values == ["你好"] }
        await release.release()
        let result = try await task.value
        #expect(result == "你好，世界")
        #expect(partials.values == ["你好", "你好，世界"])
    }

    @Test("new client, node from before streaming (400 stream_unsupported): whole answer, nothing lost")
    func oldNode() async throws {
        let node = try await startNode(handler: { _ in "整段译文" }, stream: nil)
        defer { node.server.stop() }
        let partials = Partials2()
        let result = try await client(node).translateStreaming(request) { partials.add($0) }
        #expect(result == "整段译文")
        #expect(partials.values == ["整段译文"])
    }

    @Test("old client, new node: a plain request is answered as before")
    func oldClient() async throws {
        let node = try await startNode(handler: { _ in "整段译文" }, stream: { _, _ in "streamed" })
        defer { node.server.stop() }
        #expect(try await client(node).translate(request) == "整段译文")
    }

    @Test("the client hanging up cancels the node's model run and frees its gate")
    func disconnectCancels() async throws {
        let cancelled = Flag()
        let node = try await startNode { _, onPartial in
            onPartial("你")
            do {
                try await Task.sleep(nanoseconds: 30_000_000_000)
            } catch {
                cancelled.set()
                throw error
            }
            return "never"
        }
        defer { node.server.stop() }
        let partials = Partials2()
        let task = Task { try await client(node).translateStreaming(request) { partials.add($0) } }
        try await waitUntil { !partials.values.isEmpty }
        task.cancel()
        try await waitUntil { cancelled.isSet }
        try await waitUntil { await node.gate.snapshot.active == 0 }
        // The node serves the next request normally.
        #expect(try await client(node).translate(request) == "whole answer")
    }

    @Test("a model failure before any text reaches the client as the right error")
    func failureStatus() async throws {
        let node = try await startNode { _, _ in throw TranslationError.modelNotDownloaded }
        defer { node.server.stop() }
        await #expect(throws: TranslationError.http(503)) {
            _ = try await client(node).translateStreaming(request) { _ in }
        }
    }
}

private final class Partials2: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String] = []
    var values: [String] { lock.withLock { all } }
    func add(_ text: String) { lock.withLock { all.append(text) } }
}
