import Foundation
import Network
import Testing
@testable import PeekTranCore

/// The whole pairing over a real socket on 127.0.0.1: the app's own
/// `PairingClient` / `NodePairingController` on one side, `ShareServer` and
/// `ShareService` on the other, with the "owner" approving in code.
@Suite("Pairing over loopback", .serialized)
struct PairingLoopbackTests {
    private struct Node {
        let server: ShareServer
        let service: ShareService
        let registry: ShareClientRegistry
        let port: UInt16
        var url: URL { URL(string: "http://127.0.0.1:\(port)")! }
    }

    private func startNode(timeout: TimeInterval = 120) async throws -> Node {
        let registry = ShareClientRegistry(defaults: makeTestDefaults())
        let coordinator = PairingCoordinator(registry: registry, timeout: timeout)
        let service = ShareService(registry: registry, pairing: coordinator, handler: { _ in "你好" })
        let server = ShareServer(service: service)
        let port = try await server.start(port: 0, loopbackOnly: true)
        return Node(server: server, service: service, registry: registry, port: port)
    }

    private func answerWhenAsked(_ node: Node, approve: Bool) -> Task<Void, Never> {
        Task {
            for _ in 0..<200 {
                if let request = node.service.pairing.pending().first {
                    if approve { node.service.pairing.approve(id: request.id) } else { node.service.pairing.deny(id: request.id) }
                    return
                }
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
        }
    }

    @Test("approved: the requester gets its own token, which then translates")
    func approvedEndToEnd() async throws {
        let node = try await startNode()
        defer { node.server.stop() }
        let shown = Captured2()
        let owner = answerWhenAsked(node, approve: true)
        let client = PairingClient(pollInterval: 0.05, maxWait: 20)
        let token = try await client.pair(node: node.url, deviceName: "Test laptop") { shown.add($0) }
        await owner.value

        // The code the requester showed is the one the owner saw.
        #expect(shown.strings.count == 1)
        #expect(token.hasPrefix(ShareClientRegistry.tokenPrefix))
        #expect(node.registry.clients.map(\.name) == ["Test laptop"])
        // The token works against the node like any other.
        let translator = OpenAICompatibleTranslator(
            baseURL: node.url.appendingPathComponent("v1"), model: ShareService.modelID, apiKey: token, timeout: 10)
        let result = try await translator.translate(TranslationRequest(text: "Hello", sourceCode: "en", targetCode: "zh-CN"))
        #expect(result == "你好")
        // Revoking it shuts the client out.
        node.registry.revoke(id: try #require(node.registry.clients.first).id)
        await #expect(throws: TranslationError.unauthorized) {
            _ = try await translator.translate(TranslationRequest(text: "Hello", sourceCode: "en", targetCode: "zh-CN"))
        }
    }

    @Test("the owner sees the same code the requester shows")
    func sameCode() async throws {
        let node = try await startNode()
        defer { node.server.stop() }
        let shown = Captured2()
        let seenByOwner = Captured2()
        let owner = Task {
            for _ in 0..<200 {
                if let request = node.service.pairing.pending().first {
                    seenByOwner.add(request.code)
                    node.service.pairing.approve(id: request.id)
                    return
                }
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
        }
        _ = try await PairingClient(pollInterval: 0.05, maxWait: 20).pair(node: node.url, deviceName: "A") { shown.add($0) }
        await owner.value
        #expect(shown.strings == seenByOwner.strings)
        #expect(shown.strings.count == 1)
    }

    @Test("declined: no token, no client")
    func declined() async throws {
        let node = try await startNode()
        defer { node.server.stop() }
        let owner = answerWhenAsked(node, approve: false)
        await #expect(throws: PairingClient.Failure.denied) {
            _ = try await PairingClient(pollInterval: 0.05, maxWait: 20).pair(node: node.url, deviceName: "A") { _ in }
        }
        await owner.value
        #expect(node.registry.clients.isEmpty)
    }

    @Test("unanswered: the request times out and nothing is issued")
    func timedOut() async throws {
        let node = try await startNode(timeout: 1)
        defer { node.server.stop() }
        await #expect(throws: PairingClient.Failure.expired) {
            _ = try await PairingClient(pollInterval: 0.1, maxWait: 20).pair(node: node.url, deviceName: "A") { _ in }
        }
        #expect(node.registry.clients.isEmpty)
        #expect(node.service.pairing.pending().isEmpty)
    }

    @Test("cancelling tells the node, which forgets the request")
    func cancelled() async throws {
        let node = try await startNode()
        defer { node.server.stop() }
        let shown = Captured2()
        let task = Task {
            try await PairingClient(pollInterval: 0.05, maxWait: 20).pair(node: node.url, deviceName: "A") { shown.add($0) }
        }
        for _ in 0..<200 where node.service.pairing.pending().isEmpty { try await Task.sleep(nanoseconds: 25_000_000) }
        #expect(node.service.pairing.pending().count == 1)
        task.cancel()
        _ = await task.result
        for _ in 0..<100 where !node.service.pairing.pending().isEmpty { try await Task.sleep(nanoseconds: 25_000_000) }
        #expect(node.service.pairing.pending().isEmpty)
        #expect(node.registry.clients.isEmpty)
    }

    @Test("the pairing endpoints give a stranger nothing")
    func strangers() async throws {
        let node = try await startNode()
        defer { node.server.stop() }
        func post(_ path: String, _ body: String) async throws -> (Int, String) {
            var request = URLRequest(url: node.url.appendingPathComponent(path))
            request.httpMethod = "POST"
            request.httpBody = Data(body.utf8)
            let (data, response) = try await URLSession.shared.data(for: request)
            return ((response as! HTTPURLResponse).statusCode, String(decoding: data, as: UTF8.self))
        }
        // Guessing ids / keys reveals no state and no token.
        let fake = Data(count: 32).base64EncodedString()
        let status = try await post("pair/status", #"{"id":"00","key":"\#(fake)"}"#)
        #expect(status.0 == 200)
        #expect(status.1.contains("expired"))
        #expect(!status.1.contains("ptk_") && !status.1.contains("sealed"))
        #expect(try await post("pair/request", "not json").0 == 400)
        #expect(try await post("pair/request", #"{"name":"","commit":"\#(fake)"}"#).0 == 400)
        #expect(try await post("pair/status", #"{"id":"00"}"#).0 == 400)
        var get = URLRequest(url: node.url.appendingPathComponent("pair/request"))
        get.httpMethod = "GET"
        #expect((try await URLSession.shared.data(for: get).1 as! HTTPURLResponse).statusCode == 405)
        #expect(node.registry.clients.isEmpty)
    }

    @Test("an old or foreign server is reported as not supporting pairing")
    func notANode() async throws {
        let node = try await startNode()
        defer { node.server.stop() }
        await #expect(throws: PairingClient.Failure.notANode) {
            _ = try await PairingClient().pair(node: node.url.appendingPathComponent("nope"), deviceName: "A") { _ in }
        }
    }

    @Test("a node that is not there is reported as unreachable")
    func unreachable() async throws {
        let node = try await startNode()
        let url = node.url
        node.server.stop()
        try await Task.sleep(nanoseconds: 200_000_000)
        do {
            _ = try await PairingClient().pair(node: url, deviceName: "A") { _ in }
            Issue.record("expected failure")
        } catch let failure as PairingClient.Failure {
            guard case .unreachable(let address) = failure else { Issue.record("wrong failure \(failure)"); return }
            #expect(address == "127.0.0.1:\(node.port)")
        }
    }

    @MainActor
    @Test("the controller stores the token in the credential store and points the Custom API at the node")
    func controllerAdopts() async throws {
        let node = try await startNode()
        defer { node.server.stop() }
        let credentials = InMemoryAPICredentialStore()
        let defaults = makeTestDefaults()
        let configuration = CustomAPIConfiguration(defaults: defaults, credentials: credentials)
        let url = node.url
        let controller = NodePairingController(
            configuration: configuration, client: PairingClient(pollInterval: 0.05, maxWait: 20), deviceName: "Controller test",
            resolve: { _ in url })
        let owner = answerWhenAsked(node, approve: true)
        controller.pair(with: DiscoveredNode(name: "Studio"))
        for _ in 0..<200 {
            if case .paired = controller.phase { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        await owner.value
        #expect(controller.phase == .paired("Studio"))
        #expect(configuration.settings.preset == .peekTranNode)
        #expect(configuration.settings.baseURL == "http://127.0.0.1:\(node.port)/v1")
        #expect(configuration.settings.model == ShareService.modelID)
        let token = try #require(credentials.apiKey())
        #expect(node.registry.authenticate(token: token)?.name == "Controller test")
        // The token is in the credential store (Keychain in the app), not in UserDefaults.
        for (_, value) in defaults.dictionaryRepresentation() { #expect(!"\(value)".contains(token)) }
        #expect(configuration.isConfigured)
    }

    @MainActor
    @Test("a pairing in progress survives the UI coming and going; only an explicit cancel ends it")
    func controllerOutlivesViews() async throws {
        let node = try await startNode()
        defer { node.server.stop() }
        let configuration = CustomAPIConfiguration(defaults: makeTestDefaults(), credentials: InMemoryAPICredentialStore())
        let url = node.url
        let controller = NodePairingController(
            configuration: configuration, client: PairingClient(pollInterval: 0.05, maxWait: 20), deviceName: "Tab switcher",
            resolve: { _ in url })
        controller.pair(with: DiscoveredNode(name: "Studio"))
        for _ in 0..<200 {
            if case .waiting = controller.phase { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        guard case .waiting(_, let code) = controller.phase else { Issue.record("no code shown: \(controller.phase)"); return }
        // The owner sees the same code.
        #expect(node.service.pairing.pending().first?.code == code)

        // Views disappearing and reappearing (tab switches, closing Settings) do nothing to the
        // controller: simulate with dismiss() calls and time passing.
        controller.dismiss()
        controller.dismiss()
        try await Task.sleep(nanoseconds: 600_000_000)
        #expect(controller.phase == .waiting(node: "Studio", code: code))
        #expect(node.service.pairing.pending().count == 1)
        // A second Pair press while one is running is ignored.
        controller.pair(with: DiscoveredNode(name: "Other"))
        #expect(controller.phase == .waiting(node: "Studio", code: code))

        // The owner approves later: it completes.
        node.service.pairing.approve(id: try #require(node.service.pairing.pending().first).id)
        for _ in 0..<200 {
            if case .paired = controller.phase { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(controller.phase == .paired("Studio"))
    }

    @MainActor
    @Test("cancelling from the controller withdraws the request on the node")
    func controllerCancel() async throws {
        let node = try await startNode()
        defer { node.server.stop() }
        let configuration = CustomAPIConfiguration(defaults: makeTestDefaults(), credentials: InMemoryAPICredentialStore())
        let url = node.url
        let controller = NodePairingController(
            configuration: configuration, client: PairingClient(pollInterval: 0.05, maxWait: 20), deviceName: "C", resolve: { _ in url })
        controller.pair(with: DiscoveredNode(name: "Studio"))
        for _ in 0..<200 where node.service.pairing.pending().isEmpty { try await Task.sleep(nanoseconds: 25_000_000) }
        controller.cancel()
        #expect(controller.phase == .idle)
        for _ in 0..<100 where !node.service.pairing.pending().isEmpty { try await Task.sleep(nanoseconds: 25_000_000) }
        #expect(node.service.pairing.pending().isEmpty)
    }

    @MainActor
    @Test("the controller reports a failure and leaves the configuration alone")
    func controllerFailure() async throws {
        let credentials = InMemoryAPICredentialStore(key: "keep")
        let configuration = CustomAPIConfiguration(defaults: makeTestDefaults(), credentials: credentials)
        let controller = NodePairingController(
            configuration: configuration, client: PairingClient(pollInterval: 0.05, maxWait: 5), deviceName: "x",
            resolve: { node in throw NodeResolveError.unreachable(node.name) })
        controller.pair(with: DiscoveredNode(name: "Gone"))
        for _ in 0..<100 {
            if case .failed = controller.phase { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        guard case .failed(let message) = controller.phase else { Issue.record("expected failure"); return }
        #expect(message.contains("Gone"))
        #expect(credentials.apiKey() == "keep")
    }
}

/// Real Bonjour on this Mac: a node announces itself and a browser finds it.
/// Needs Local Network access and a few seconds, so it is opt-in:
/// `PEEKTRAN_RUN_BONJOUR_TESTS=1 swift test --filter BonjourDiscoveryTests`
@Suite("Bonjour discovery", .serialized, .enabled(if: ProcessInfo.processInfo.environment["PEEKTRAN_RUN_BONJOUR_TESTS"] == "1"))
struct BonjourDiscoveryTests {
    @MainActor
    @Test("a node that is on is found, resolved and paired with; once off it disappears")
    func advertiseAndFind() async throws {
        let defaults = makeTestDefaults()
        let registry = ShareClientRegistry(defaults: defaults)
        let service = ShareService(registry: registry, handler: { _ in "ok" })
        let server = ShareServer(service: service)
        let name = "PeekTranTest-\(UUID().uuidString.prefix(6))"
        let ad = NodeAdvertisement(name: name, nodeID: NodeAdvertisement.installationID(defaults: defaults))
        _ = try await server.start(port: 0, advertise: ad)

        let browser = NodeBrowser(defaults: defaults)
        browser.start()
        defer { browser.stop(); server.stop() }
        var found: DiscoveredNode?
        for _ in 0..<200 {
            found = browser.nodes.first { $0.name.hasPrefix("PeekTranTest-") && $0.name.contains(name.suffix(6)) }
            if found != nil { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let node = try #require(found, "the node never showed up in the browser (state: \(browser.state))")
        #expect(node.isThisMac)

        let url = try await NodeResolver.resolve(node)
        #expect(url.scheme == "http")
        // The resolved address is the node: pair with it for real.
        let owner = Task {
            for _ in 0..<400 {
                if let request = service.pairing.pending().first { service.pairing.approve(id: request.id); return }
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
        }
        let token = try await PairingClient(pollInterval: 0.1, maxWait: 30).pair(node: url, deviceName: "Bonjour test") { _ in }
        await owner.value
        #expect(registry.authenticate(token: token)?.name == "Bonjour test")

        server.stop()
        for _ in 0..<200 where browser.nodes.contains(where: { $0.name == node.name }) { try await Task.sleep(nanoseconds: 100_000_000) }
        #expect(!browser.nodes.contains { $0.name == node.name })
    }
}

/// What the browser says when it hears nothing. With nobody advertising, the
/// answer depends only on whether this Mac expected its own node.
@MainActor
@Suite("Discovery silence", .serialized)
struct DiscoverySilenceTests {
    private func wait(_ browser: NodeBrowser, until done: (DiscoveryState) -> Bool) async throws {
        for _ in 0..<100 where !done(browser.state) { try await Task.sleep(nanoseconds: 50_000_000) }
    }

    @Test("silence with no expectation is reported as none found, not as an endless search")
    func noneFound() async throws {
        let browser = NodeBrowser(defaults: makeTestDefaults(), quietTimeout: 0.3)
        browser.start()
        defer { browser.stop() }
        #expect(browser.state == .searching)
        try await wait(browser) { $0 != .searching }
        #expect(browser.state == .noneFound)
    }

    @Test("a Mac that is sharing but cannot see its own node is told Local Network access is the likely cause")
    func ownNodeMissing() async throws {
        let browser = NodeBrowser(defaults: makeTestDefaults(), quietTimeout: 0.3)
        browser.start(expectingOwnNode: true)
        defer { browser.stop() }
        try await wait(browser) { $0 != .searching }
        guard case .blocked(let message) = browser.state else { Issue.record("expected blocked, got \(browser.state)"); return }
        #expect(message.contains("Local Network"))
    }

    @Test("stopping clears the state")
    func stops() {
        let browser = NodeBrowser(defaults: makeTestDefaults(), quietTimeout: 0.3)
        browser.start()
        browser.stop()
        #expect(browser.state == .idle)
    }
}
