import Foundation
import Testing
@testable import PeekTranCore

@Suite("Share service")
struct ShareServiceTests {
    private let lan = "192.168.1.20"

    private func makeService(
        gate: RequestGate = RequestGate(), events: Captured2? = nil,
        handler: @escaping ShareChatHandler = { _ in "你好" }
    ) throws -> (ShareService, String) {
        let registry = ShareClientRegistry(defaults: makeTestDefaults())
        let (_, token) = try #require(registry.create(name: "Laptop"))
        return (ShareService(registry: registry, gate: gate, handler: handler, onEvent: { events?.add($0) }), token)
    }

    private func chat(_ token: String?, body: String? = nil) -> HTTPRequest {
        var headers = ["content-type": "application/json"]
        if let token { headers["authorization"] = "Bearer \(token)" }
        let body = body ?? #"{"model":"x","messages":[{"role":"user","content":"hello"}]}"#
        return HTTPRequest(method: "POST", path: "/v1/chat/completions", headers: headers, body: Data(body.utf8))
    }

    private func json(_ response: HTTPResponse) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
    }

    @Test("/health answers without a token")
    func health() async throws {
        let (service, _) = try makeService()
        let response = await service.respond(to: HTTPRequest(method: "GET", path: "/health"), from: lan)
        #expect(response.status == 200)
        #expect(try json(response)["status"] as? String == "ok")
    }

    @Test("/v1/models needs a token and lists one model")
    func models() async throws {
        let (service, token) = try makeService()
        let request = HTTPRequest(method: "GET", path: "/v1/models", headers: ["authorization": "Bearer \(token)"])
        let response = await service.respond(to: request, from: lan)
        #expect(response.status == 200)
        let data = try #require(try json(response)["data"] as? [[String: Any]])
        #expect(data.first?["id"] as? String == ShareService.modelID)
        #expect(await service.respond(to: HTTPRequest(method: "GET", path: "/v1/models"), from: lan).status == 401)
    }

    @Test("a chat completion is forwarded and answered in OpenAI shape")
    func completion() async throws {
        let seen = Captured2()
        let (service, token) = try makeService { messages in
            seen.add(messages.map(\.content).joined(separator: "|"))
            return "你好"
        }
        let response = await service.respond(to: chat(token), from: lan)
        #expect(response.status == 200)
        let object = try json(response)
        let choice = try #require((object["choices"] as? [[String: Any]])?.first)
        #expect((choice["message"] as? [String: Any])?["content"] as? String == "你好")
        #expect(choice["finish_reason"] as? String == "stop")
        #expect(object["object"] as? String == "chat.completion")
        #expect(seen.strings == ["hello"])
    }

    @Test("missing, wrong and revoked tokens get 401 and never reach the model")
    func authentication() async throws {
        let called = Captured2()
        let registry = ShareClientRegistry(defaults: makeTestDefaults())
        let (client, token) = try #require(registry.create(name: "A"))
        let service = ShareService(registry: registry, handler: { _ in called.add("x"); return "ok" })
        #expect(await service.respond(to: chat(nil), from: lan).status == 401)
        #expect(await service.respond(to: chat("ptk_wrong"), from: lan).status == 401)
        #expect(await service.respond(to: chat(token), from: lan).status == 200)
        registry.revoke(id: client.id)
        #expect(await service.respond(to: chat(token), from: lan).status == 401)
        #expect(called.strings.count == 1)
    }

    @Test("guessing tokens gets a source blocked with 429, even for the right token")
    func guessing() async throws {
        let (service, token) = try makeService()
        for _ in 0..<10 { #expect(await service.respond(to: chat("nope"), from: lan).status == 401) }
        let blocked = await service.respond(to: chat(token), from: lan)
        #expect(blocked.status == 429)
        #expect(blocked.headers["Retry-After"] != nil)
        // Another source is unaffected.
        #expect(await service.respond(to: chat(token), from: "192.168.1.21").status == 200)
    }

    @Test("sources outside this Mac, the LAN and Tailscale are refused")
    func publicSource() async throws {
        let called = Captured2()
        let (service, token) = try makeService { _ in called.add("x"); return "ok" }
        for source in ["8.8.8.8", "2001:4860:4860::8888", "::ffff:1.2.3.4"] {
            #expect(await service.respond(to: chat(token), from: source).status == 403)
            #expect(await service.respond(to: HTTPRequest(method: "GET", path: "/health"), from: source).status == 403)
        }
        #expect(await service.respond(to: chat(token), from: "100.64.0.9").status == 200)
        #expect(called.strings.count == 1)
    }

    @Test("bad bodies and unsupported options are 400; unknown paths 404; wrong methods 405")
    func badRequests() async throws {
        let (service, token) = try makeService()
        for body in ["not json", "{}", #"{"messages":[]}"#, #"{"messages":[{"role":"user"}]}"#,
                     #"{"stream":true,"messages":[{"role":"user","content":"a"}]}"#] {
            #expect(await service.respond(to: chat(token, body: body), from: lan).status == 400, "\(body)")
        }
        #expect(await service.respond(to: HTTPRequest(method: "GET", path: "/nope"), from: lan).status == 404)
        #expect(await service.respond(to: HTTPRequest(method: "GET", path: "/v1/chat/completions"), from: lan).status == 405)
    }

    @Test("content given as an array of text parts is accepted")
    func contentParts() async throws {
        let seen = Captured2()
        let (service, token) = try makeService { messages in seen.add(messages[0].content); return "ok" }
        let body = #"{"messages":[{"role":"user","content":[{"type":"text","text":"a"},{"type":"text","text":"b"}]}]}"#
        #expect(await service.respond(to: chat(token, body: body), from: lan).status == 200)
        #expect(seen.strings == ["a\nb"])
    }

    @Test("a full queue answers 429 busy; a missing model answers 503; other failures 500")
    func overloadAndFailures() async throws {
        // Queue: 1 running + 0 waiting allowed.
        let release = AsyncGate()
        let (service, token) = try makeService(gate: RequestGate(maxActive: 1, maxWaiting: 0, maxWait: 5)) { _ in
            await release.wait()
            return "slow"
        }
        let running = Task { await service.respond(to: chat(token), from: lan) }
        try await waitUntil { await service.gate.snapshot.active == 1 }
        let busy = await service.respond(to: chat(token), from: lan)
        #expect(busy.status == 429)
        #expect(busy.headers["Retry-After"] != nil)
        await release.open()
        #expect(await running.value.status == 200)

        let (missing, token2) = try makeService { _ in throw TranslationError.modelNotDownloaded }
        #expect(await missing.respond(to: chat(token2), from: lan).status == 503)
        let (broken, token3) = try makeService { _ in throw TranslationError.localModel("boom") }
        let failed = await broken.respond(to: chat(token3), from: lan)
        #expect(failed.status == 500)
        // The slot is released after a failure.
        #expect(await broken.gate.snapshot.active == 0)
    }

    @Test("requests are serialized: with one slot, two requests never overlap")
    func serialized() async throws {
        let counter = Overlap()
        let (service, token) = try makeService { _ in
            await counter.enter()
            try? await Task.sleep(nanoseconds: 30_000_000)
            await counter.leave()
            return "ok"
        }
        let results = await withTaskGroup(of: Int.self) { group -> [Int] in
            for _ in 0..<4 { group.addTask { await service.respond(to: self.chat(token), from: self.lan).status } }
            return await group.reduce(into: []) { $0.append($1) }
        }
        #expect(results == [200, 200, 200, 200])
        #expect(await counter.maxSeen == 1)
    }

    @Test("events carry method, path, status and client, and no text")
    func eventsHoldNoText() async throws {
        let events = Captured2()
        let (service, token) = try makeService(events: events)
        let secret = "my secret sentence"
        _ = await service.respond(to: chat(token, body: #"{"messages":[{"role":"user","content":"\#(secret)"}]}"#), from: lan)
        let event = try #require(events.events.first)
        #expect(event.status == 200)
        #expect(event.clientName == "Laptop")
        #expect(event.path == "/v1/chat/completions")
        #expect(event.inputCharacters == secret.count)
        #expect(!"\(event)".contains(secret))
    }
}

final class Captured2: @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String] = []
    private var stored: [ShareEvent] = []
    var strings: [String] { lock.withLock { texts } }
    var events: [ShareEvent] { lock.withLock { stored } }
    func add(_ text: String) { lock.withLock { texts.append(text) } }
    func add(_ event: ShareEvent) { lock.withLock { stored.append(event) } }
}

actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

actor Overlap {
    private var current = 0
    private(set) var maxSeen = 0
    func enter() { current += 1; maxSeen = max(maxSeen, current) }
    func leave() { current -= 1 }
}
