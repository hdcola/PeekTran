import Foundation
import Testing
@testable import PeekTranCore

@Suite("Share clients and tokens")
struct ShareClientRegistryTests {
    @Test("a created token authenticates; a wrong one does not")
    func createAndAuthenticate() throws {
        let registry = ShareClientRegistry(defaults: makeTestDefaults())
        let (client, token) = try #require(registry.create(name: " Laptop "))
        #expect(client.name == "Laptop")
        #expect(token.hasPrefix("ptk_"))
        #expect(token.count > 40)
        #expect(registry.authenticate(token: token)?.id == client.id)
        #expect(registry.authenticate(token: token + "x") == nil)
        #expect(registry.authenticate(token: "") == nil)
        #expect(registry.authenticate(token: String(repeating: "a", count: 1000)) == nil)
    }

    @Test("each client gets its own token, and revoking one leaves the others")
    func independentRevocation() throws {
        let registry = ShareClientRegistry(defaults: makeTestDefaults())
        let a = try #require(registry.create(name: "A"))
        let b = try #require(registry.create(name: "B"))
        #expect(a.token != b.token)
        registry.revoke(id: a.client.id)
        #expect(registry.authenticate(token: a.token) == nil)
        #expect(registry.authenticate(token: b.token)?.name == "B")
        #expect(registry.clients.map(\.name) == ["B"])
    }

    @Test("only a hash is stored, never the token, and it survives a restart")
    func persistedAsHash() throws {
        let defaults = makeTestDefaults()
        let registry = ShareClientRegistry(defaults: defaults)
        let (client, token) = try #require(registry.create(name: "Phone"))
        let stored = try #require(defaults.data(forKey: ShareClientRegistry.defaultsKey))
        #expect(!String(decoding: stored, as: UTF8.self).contains(token))
        #expect(client.tokenHash != token)
        #expect(client.tokenHint == String(token.prefix(8)))

        let reloaded = ShareClientRegistry(defaults: defaults)
        #expect(reloaded.authenticate(token: token)?.name == "Phone")
        reloaded.revoke(id: client.id)
        #expect(ShareClientRegistry(defaults: defaults).clients.isEmpty)
    }

    @Test("names are single-line, trimmed, capped, and may not be empty")
    func names() throws {
        let registry = ShareClientRegistry(defaults: makeTestDefaults())
        #expect(registry.create(name: "   ") == nil)
        #expect(try #require(registry.create(name: "Line one\nline two")).client.name == "Line one")
        #expect(try #require(registry.create(name: String(repeating: "x", count: 100))).client.name.count == ShareClientRegistry.maxNameLength)
    }

    @Test("using a token stamps its last-used time")
    func lastUsed() throws {
        let registry = ShareClientRegistry(defaults: makeTestDefaults())
        let (client, token) = try #require(registry.create(name: "A"))
        #expect(client.lastUsedAt == nil)
        let now = Date()
        _ = registry.authenticate(token: token, now: now)
        #expect(registry.clients.first?.lastUsedAt == now)
    }

    @Test("the list has a cap")
    func cap() {
        let registry = ShareClientRegistry(defaults: makeTestDefaults())
        for index in 0..<ShareClientRegistry.maxClients { #expect(registry.create(name: "c\(index)") != nil) }
        #expect(registry.create(name: "one too many") == nil)
    }
}

@Suite("Share request gate")
struct RequestGateTests {
    @Test("one runs, the rest queue in order, and the queue is bounded")
    func queueing() async throws {
        let gate = RequestGate(maxActive: 1, maxWaiting: 2, maxWait: 5)
        try await gate.acquire()
        let order = OrderLog()
        let first = Task { try await gate.acquire(); await order.add(1); await gate.release() }
        try await waitUntil { await gate.snapshot.queued == 1 }
        let second = Task { try await gate.acquire(); await order.add(2); await gate.release() }
        try await waitUntil { await gate.snapshot.queued == 2 }
        await #expect(throws: RequestGate.GateError.queueFull) { try await gate.acquire() }

        await gate.release()
        try await first.value
        try await second.value
        #expect(await order.values == [1, 2])
        #expect(await gate.snapshot == .init(active: 0, queued: 0))
    }

    @Test("a waiter gives up after maxWait")
    func waitsTooLong() async throws {
        let gate = RequestGate(maxActive: 1, maxWaiting: 2, maxWait: 0.1)
        try await gate.acquire()
        await #expect(throws: RequestGate.GateError.waitedTooLong) { try await gate.acquire() }
        #expect(await gate.snapshot.queued == 0)
        await gate.release()
        try await gate.acquire() // the slot is free again
        await gate.release()
    }

    @Test("a cancelled waiter leaves the queue")
    func cancelled() async throws {
        let gate = RequestGate(maxActive: 1, maxWaiting: 2, maxWait: 5)
        try await gate.acquire()
        let waiter = Task { try await gate.acquire() }
        try await waitUntil { await gate.snapshot.queued == 1 }
        waiter.cancel()
        await #expect(throws: CancellationError.self) { try await waiter.value }
        #expect(await gate.snapshot.queued == 0)
        await gate.release()
    }

    @Test("repeated wrong tokens block a source for a while")
    func authLimiter() {
        var limiter = AuthFailureLimiter(maxFailures: 3, window: 60)
        let start = Date()
        for _ in 0..<3 {
            let blocked = limiter.isBlocked("10.0.0.1", now: start)
            #expect(!blocked)
            limiter.recordFailure("10.0.0.1", now: start)
        }
        let blockedNow = limiter.isBlocked("10.0.0.1", now: start)
        let otherSource = limiter.isBlocked("10.0.0.2", now: start)
        let later = limiter.isBlocked("10.0.0.1", now: start.addingTimeInterval(61))
        #expect(blockedNow)
        #expect(!otherSource)
        #expect(!later)
    }
}

actor OrderLog {
    private(set) var values: [Int] = []
    func add(_ value: Int) { values.append(value) }
}

func waitUntil(timeout: TimeInterval = 5, _ condition: @escaping () async -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    Issue.record("condition not met within \(timeout) s")
}

@MainActor
func waitUntilMain(timeout: TimeInterval = 5, _ condition: @MainActor () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    Issue.record("condition not met within \(timeout) s")
}
