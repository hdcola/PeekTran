import CryptoKit
import Foundation
import Testing
@testable import PeekTranCore

@Suite("Pairing — the node's side")
struct PairingCoordinatorTests {
    private struct Requester {
        let key = Curve25519.KeyAgreement.PrivateKey()
        var publicKey: Data { key.publicKey.rawRepresentation }
    }

    private func make(timeout: TimeInterval = 120) -> (PairingCoordinator, ShareClientRegistry) {
        let registry = ShareClientRegistry(defaults: makeTestDefaults())
        return (PairingCoordinator(registry: registry, timeout: timeout), registry)
    }

    /// Runs steps 1 and 2 and returns what the requester knows.
    private func startPairing(
        _ coordinator: PairingCoordinator, as requester: Requester = Requester(), name: String = "Laptop",
        source: String = "192.168.1.20", now: Date = Date()
    ) throws -> (id: String, serverKey: Data, requester: Requester) {
        let made = try coordinator.request(name: name, commit: PairingCrypto.commitment(for: requester.publicKey), source: source, now: now)
        try coordinator.reveal(id: made.id, clientKey: requester.publicKey, now: now)
        return (made.id, made.serverKey, requester)
    }

    @Test("both sides compute the same code; a different key gives a different one")
    func codesMatch() throws {
        let (coordinator, _) = make()
        let started = try startPairing(coordinator)
        let shown = try #require(coordinator.pending().first)
        #expect(shown.code == PairingCrypto.code(clientKey: started.requester.publicKey, serverKey: started.serverKey))
        #expect(shown.code.count == 7)
        #expect(shown.name == "Laptop")
        #expect(PairingCrypto.code(clientKey: Requester().publicKey, serverKey: started.serverKey) != shown.code)
    }

    @Test("nothing is handed out before the owner approves")
    func noTokenBeforeApproval() throws {
        let (coordinator, registry) = make()
        let started = try startPairing(coordinator)
        #expect(try coordinator.status(id: started.id, clientKey: started.requester.publicKey) == .waiting)
        #expect(registry.clients.isEmpty)
        // Asking again, as someone who does not hold the key, learns nothing either.
        #expect(try coordinator.status(id: started.id, clientKey: Requester().publicKey) == .expired)
        #expect(registry.clients.isEmpty)
    }

    @Test("approval makes a client, and its token opens only for the requester, once")
    func approve() throws {
        let (coordinator, registry) = make()
        let started = try startPairing(coordinator)
        #expect(coordinator.approve(id: started.id))
        guard case .approved(let sealed) = try coordinator.status(id: started.id, clientKey: started.requester.publicKey) else {
            Issue.record("expected approval"); return
        }
        let token = try PairingCrypto.open(sealed: sealed, id: started.id, clientKey: started.requester.key, serverKey: started.serverKey)
        #expect(token.hasPrefix(ShareClientRegistry.tokenPrefix))
        #expect(registry.authenticate(token: token)?.name == "Laptop")
        // Someone else's key cannot open it.
        #expect(throws: (any Error).self) {
            try PairingCrypto.open(sealed: sealed, id: started.id, clientKey: Requester().key, serverKey: started.serverKey)
        }
        // Handed over once.
        #expect(try coordinator.status(id: started.id, clientKey: started.requester.publicKey) == .expired)
        #expect(coordinator.pending().isEmpty)
    }

    @Test("a declined request gets no token and no client")
    func deny() throws {
        let (coordinator, registry) = make()
        let started = try startPairing(coordinator)
        coordinator.deny(id: started.id)
        #expect(try coordinator.status(id: started.id, clientKey: started.requester.publicKey) == .denied)
        #expect(registry.clients.isEmpty)
        #expect(!coordinator.approve(id: started.id))
    }

    @Test("revealing a key that does not match the commitment is refused and drops the request")
    func commitmentIsChecked() throws {
        let (coordinator, _) = make()
        let honest = Requester()
        let made = try coordinator.request(name: "Mallory", commit: PairingCrypto.commitment(for: honest.publicKey), source: "10.0.0.2")
        #expect(throws: PairingError.invalid) { try coordinator.reveal(id: made.id, clientKey: Requester().publicKey) }
        #expect(coordinator.pending().isEmpty)
        #expect(throws: PairingError.notFound) { try coordinator.reveal(id: made.id, clientKey: honest.publicKey) }
    }

    @Test("a request only shows for the owner after the key is revealed")
    func hiddenUntilRevealed() throws {
        let (coordinator, _) = make()
        let requester = Requester()
        let made = try coordinator.request(name: "Laptop", commit: PairingCrypto.commitment(for: requester.publicKey), source: "10.0.0.2")
        #expect(coordinator.pending().isEmpty)
        #expect(!coordinator.approve(id: made.id))
    }

    @Test("an unanswered request times out and cannot be approved afterwards")
    func timeout() throws {
        let (coordinator, registry) = make(timeout: 120)
        let start = Date()
        let started = try startPairing(coordinator, now: start)
        #expect(coordinator.pending(now: start.addingTimeInterval(60)).count == 1)
        #expect(coordinator.pending(now: start.addingTimeInterval(121)).isEmpty)
        #expect(!coordinator.approve(id: started.id, now: start.addingTimeInterval(122)))
        #expect(try coordinator.status(id: started.id, clientKey: started.requester.publicKey, now: start.addingTimeInterval(122)) == .expired)
        #expect(registry.clients.isEmpty)
    }

    @Test("a client approved but never collected is revoked, not left behind")
    func uncollectedIsRevoked() throws {
        let (coordinator, registry) = make(timeout: 120)
        let start = Date()
        let started = try startPairing(coordinator, now: start)
        #expect(coordinator.approve(id: started.id, now: start.addingTimeInterval(100)))
        #expect(registry.clients.count == 1)
        coordinator.sweep(now: start.addingTimeInterval(200))
        #expect(registry.clients.isEmpty)
    }

    @Test("a requester that gives up removes its request; an approved one is revoked")
    func cancel() throws {
        let (coordinator, registry) = make()
        let first = try startPairing(coordinator)
        coordinator.cancel(id: first.id, clientKey: Requester().publicKey)
        #expect(coordinator.pending().count == 1)     // wrong key: ignored
        coordinator.cancel(id: first.id, clientKey: first.requester.publicKey)
        #expect(coordinator.pending().isEmpty)

        let second = try startPairing(coordinator)
        coordinator.approve(id: second.id)
        coordinator.cancel(id: second.id, clientKey: second.requester.publicKey)
        #expect(registry.clients.isEmpty)
    }

    @Test("one live request per address, three overall")
    func limits() throws {
        let (coordinator, _) = make()
        _ = try startPairing(coordinator, source: "10.0.0.1")
        #expect(throws: PairingError.tooMany) { _ = try startPairing(coordinator, source: "10.0.0.1") }
        _ = try startPairing(coordinator, source: "10.0.0.2")
        _ = try startPairing(coordinator, source: "10.0.0.3")
        #expect(throws: PairingError.tooMany) { _ = try startPairing(coordinator, source: "10.0.0.4") }
    }

    @Test("an address that keeps asking is slowed down, and may ask again after a minute")
    func rateLimit() throws {
        let (coordinator, _) = make()
        let start = Date()
        for index in 0..<PairingCoordinator.maxRequestsPerWindow {
            let made = try coordinator.request(
                name: "Spam", commit: PairingCrypto.commitment(for: Requester().publicKey), source: "10.0.0.9",
                now: start.addingTimeInterval(Double(index)))
            coordinator.cancel(id: made.id, clientKey: Data())   // the requester gave up: frees the slot
        }
        #expect(throws: PairingError.tooMany) {
            _ = try coordinator.request(name: "Spam", commit: PairingCrypto.commitment(for: Requester().publicKey), source: "10.0.0.9", now: start.addingTimeInterval(10))
        }
        _ = try coordinator.request(name: "Spam", commit: PairingCrypto.commitment(for: Requester().publicKey), source: "10.0.0.9", now: start.addingTimeInterval(80))
    }

    @Test("names are cleaned and bad input refused")
    func input() throws {
        let (coordinator, _) = make()
        #expect(throws: PairingError.invalid) { _ = try coordinator.request(name: "  ", commit: Data(count: 32), source: "a") }
        #expect(throws: PairingError.invalid) { _ = try coordinator.request(name: "x", commit: Data(count: 5), source: "a") }
        let requester = Requester()
        _ = try startPairing(coordinator, as: requester, name: "Line one\nline two " + String(repeating: "x", count: 100))
        let name = try #require(coordinator.pending().first?.name)
        #expect(name.count <= ShareClientRegistry.maxNameLength)
        #expect(!name.contains("\n"))
    }

    @Test("switching sharing off drops every request and revokes uncollected clients")
    func reset() throws {
        let (coordinator, registry) = make()
        let started = try startPairing(coordinator)
        coordinator.approve(id: started.id)
        coordinator.reset()
        #expect(registry.clients.isEmpty)
        #expect(coordinator.pending().isEmpty)
    }

    @Test("the owner's list changes are announced")
    func announces() throws {
        let (coordinator, _) = make()
        let count = Captured2()
        coordinator.setOnChange { count.add("changed") }
        let started = try startPairing(coordinator)
        coordinator.deny(id: started.id)
        #expect(count.strings.count >= 2)
    }
}
