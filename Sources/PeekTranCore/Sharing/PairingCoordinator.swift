import CryptoKit
import Foundation

/// The cryptography both sides of a pairing share. The two sides each make a
/// throw-away Curve25519 key. The client commits to its key first (a hash), so
/// nobody in the middle can pick a key after seeing the other's; both sides
/// then derive the same short code from the two public keys and show it, and
/// the owner of the node only approves when the codes match. The token is
/// sealed with the key agreed between the two, so it never crosses the network
/// in the clear.
public enum PairingCrypto {
    static let label = Data("peektran-pair-v1".utf8)

    public static func commitment(for publicKey: Data) -> Data {
        Data(SHA256.hash(data: label + Data("|commit|".utf8) + publicKey))
    }

    /// Six digits, shown as "123 456" on both screens.
    public static func code(clientKey: Data, serverKey: Data) -> String {
        let digest = SHA256.hash(data: label + Data("|code|".utf8) + clientKey + Data("|".utf8) + serverKey)
        let value = digest.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } % 1_000_000
        let text = String(format: "%06d", value)
        return text.prefix(3) + " " + text.suffix(3)
    }

    private static func key(_ secret: SharedSecret, id: String) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: label, sharedInfo: Data(id.utf8), outputByteCount: 32)
    }

    static func seal(token: String, id: String, serverKey: Curve25519.KeyAgreement.PrivateKey, clientKey: Data) throws -> Data {
        let peer = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: clientKey)
        let secret = try serverKey.sharedSecretFromKeyAgreement(with: peer)
        let box = try ChaChaPoly.seal(Data(token.utf8), using: key(secret, id: id), authenticating: Data(id.utf8))
        return box.combined
    }

    public static func open(sealed: Data, id: String, clientKey: Curve25519.KeyAgreement.PrivateKey, serverKey: Data) throws -> String {
        let peer = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: serverKey)
        let secret = try clientKey.sharedSecretFromKeyAgreement(with: peer)
        let box = try ChaChaPoly.SealedBox(combined: sealed)
        let plain = try ChaChaPoly.open(box, using: key(secret, id: id), authenticating: Data(id.utf8))
        guard let token = String(data: plain, encoding: .utf8) else { throw CryptoKitError.incorrectParameterSize }
        return token
    }
}

/// A pairing request waiting for the node's owner, as Settings shows it.
public struct PairingRequestInfo: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    /// The code the requester shows too — approve only if they match.
    public var code: String
    public var source: String
    public var expiresAt: Date
}

public enum PairingError: Error, Equatable, Sendable {
    /// Too many requests from this address, or too many waiting overall.
    case tooMany
    case invalid
    case notFound
}

public enum PairingStatus: Equatable, Sendable {
    case waiting
    case approved(sealedToken: Data)
    case denied
    case expired
}

/// The node's side of pairing. Holds requests in memory only; nothing is
/// handed out until the owner approves, and a request that is not approved in
/// `timeout` seconds vanishes. Thread-safe.
public final class PairingCoordinator: @unchecked Sendable {
    public static let defaultTimeout: TimeInterval = 120
    public static let maxPending = 3
    public static let maxRequestsPerWindow = 5
    public static let rateWindow: TimeInterval = 60

    private enum Phase {
        case awaitingReveal
        case awaitingDecision
        case approved(sealed: Data, clientID: UUID)
        case denied
    }

    private struct Entry {
        var id: String
        var name: String
        var source: String
        var commit: Data
        var serverKey: Curve25519.KeyAgreement.PrivateKey
        var clientKey: Data?
        var code: String?
        var created: Date
        var phase: Phase
    }

    public let timeout: TimeInterval
    private let registry: ShareClientRegistry
    private let lock = NSLock()
    private var entries: [Entry] = []
    private var recent: [String: [Date]] = [:]
    private var onChange: (@Sendable () -> Void)?

    public init(registry: ShareClientRegistry, timeout: TimeInterval = PairingCoordinator.defaultTimeout) {
        self.registry = registry
        self.timeout = timeout
    }

    /// Called (from any thread) whenever the list of requests waiting for the owner changes.
    public func setOnChange(_ handler: (@Sendable () -> Void)?) { lock.withLock { onChange = handler } }

    // MARK: - Requester side (HTTP)

    /// Step 1: the requester names itself and commits to its key.
    public func request(name: String, commit: Data, source: String, now: Date = Date()) throws -> (id: String, serverKey: Data, expiresIn: TimeInterval) {
        let name = ShareClientRegistry.sanitizedName(name)
        guard !name.isEmpty, commit.count == 32 else { throw PairingError.invalid }
        let (result, changed): ((String, Data, TimeInterval), Bool) = try lock.withLock {
            let changed = sweepLocked(now)
            let window = (recent[source] ?? []).filter { now.timeIntervalSince($0) < Self.rateWindow }
            guard window.count < Self.maxRequestsPerWindow else {
                recent[source] = window
                throw PairingError.tooMany
            }
            // One live request per address, and a handful overall.
            let live = entries.filter { entry in
                switch entry.phase {
                case .awaitingReveal, .awaitingDecision: return true
                default: return false
                }
            }
            guard live.count < Self.maxPending, !live.contains(where: { $0.source == source }) else { throw PairingError.tooMany }
            recent[source] = window + [now]
            var bytes = [UInt8](repeating: 0, count: 16)
            for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255) }
            let id = bytes.map { String(format: "%02x", $0) }.joined()
            let key = Curve25519.KeyAgreement.PrivateKey()
            entries.append(Entry(
                id: id, name: name, source: source, commit: commit, serverKey: key, clientKey: nil, code: nil,
                created: now, phase: .awaitingReveal))
            return ((id, key.publicKey.rawRepresentation, timeout), changed)
        }
        if changed { notify() }
        return result
    }

    /// Step 2: the requester reveals its key; it must match the commitment.
    /// Only now does the request appear for the owner, with its code.
    public func reveal(id: String, clientKey: Data, now: Date = Date()) throws {
        let changed: Bool = try lock.withLock {
            var changed = sweepLocked(now)
            guard let index = entries.firstIndex(where: { $0.id == id }) else { throw PairingError.notFound }
            guard case .awaitingReveal = entries[index].phase else { throw PairingError.invalid }
            guard clientKey.count == 32, PairingCrypto.commitment(for: clientKey) == entries[index].commit else {
                entries.remove(at: index)
                throw PairingError.invalid
            }
            entries[index].clientKey = clientKey
            entries[index].code = PairingCrypto.code(clientKey: clientKey, serverKey: entries[index].serverKey.publicKey.rawRepresentation)
            entries[index].phase = .awaitingDecision
            changed = true
            return changed
        }
        if changed { notify() }
    }

    /// Step 3 (polled): where the request stands. An approved answer is given
    /// once; the request is forgotten after it.
    public func status(id: String, clientKey: Data, now: Date = Date()) throws -> PairingStatus {
        let (status, changed): (PairingStatus, Bool) = try lock.withLock {
            let changed = sweepLocked(now)
            guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].clientKey == clientKey else {
                // Unknown, expired or someone else's: indistinguishable on purpose.
                if clientKey.count == 32 { return (.expired, changed) }
                throw PairingError.notFound
            }
            switch entries[index].phase {
            case .awaitingReveal, .awaitingDecision: return (.waiting, changed)
            case .denied:
                entries.remove(at: index)
                return (.denied, changed)
            case .approved(let sealed, _):
                entries.remove(at: index)
                return (.approved(sealedToken: sealed), changed)
            }
        }
        if changed { notify() }
        return status
    }

    /// The requester gave up.
    public func cancel(id: String, clientKey: Data) {
        let changed: Bool = lock.withLock {
            guard let index = entries.firstIndex(where: { $0.id == id }),
                  entries[index].clientKey == clientKey || entries[index].clientKey == nil
            else { return false }
            if case .approved(_, let clientID) = entries[index].phase { registry.revoke(id: clientID) }
            entries.remove(at: index)
            return true
        }
        if changed { notify() }
    }

    // MARK: - Owner side (Settings)

    /// Requests whose code is ready and are waiting for a decision.
    public func pending(now: Date = Date()) -> [PairingRequestInfo] {
        let (list, changed): ([PairingRequestInfo], Bool) = lock.withLock {
            let changed = sweepLocked(now)
            let list = entries.compactMap { entry -> PairingRequestInfo? in
                guard case .awaitingDecision = entry.phase, let code = entry.code else { return nil }
                return PairingRequestInfo(
                    id: entry.id, name: entry.name, code: code, source: entry.source,
                    expiresAt: entry.created.addingTimeInterval(timeout))
            }
            return (list, changed)
        }
        if changed { notify() }
        return list
    }

    /// Makes the requester's client and seals its token for it. False when the
    /// request is gone or the client list is full.
    @discardableResult
    public func approve(id: String, now: Date = Date()) -> Bool {
        let ok: Bool = lock.withLock {
            _ = sweepLocked(now)
            guard let index = entries.firstIndex(where: { $0.id == id }), case .awaitingDecision = entries[index].phase,
                  let clientKey = entries[index].clientKey,
                  let created = registry.create(name: entries[index].name, now: now),
                  let sealed = try? PairingCrypto.seal(token: created.token, id: id, serverKey: entries[index].serverKey, clientKey: clientKey)
            else { return false }
            entries[index].phase = .approved(sealed: sealed, clientID: created.client.id)
            return true
        }
        notify()
        return ok
    }

    public func deny(id: String) {
        lock.withLock {
            guard let index = entries.firstIndex(where: { $0.id == id }), case .awaitingDecision = entries[index].phase else { return }
            entries[index].phase = .denied
        }
        notify()
    }

    /// Drops what has timed out. Call periodically so the list in Settings empties on its own.
    public func sweep(now: Date = Date()) {
        if lock.withLock({ sweepLocked(now) }) { notify() }
    }

    /// Everything goes (the node is switched off): approved-but-uncollected clients are revoked.
    public func reset() {
        lock.withLock {
            for entry in entries { if case .approved(_, let clientID) = entry.phase { registry.revoke(id: clientID) } }
            entries.removeAll()
            recent.removeAll()
        }
        notify()
    }

    // MARK: - Private

    /// Removes expired entries (revoking a client that was approved but never
    /// collected its token). True when something visible changed.
    private func sweepLocked(_ now: Date) -> Bool {
        var changed = false
        entries.removeAll { entry in
            let age = now.timeIntervalSince(entry.created)
            switch entry.phase {
            case .awaitingReveal:
                // A requester that never revealed has 20 s; nobody sees it.
                return age > min(timeout, 20)
            case .awaitingDecision:
                if age > timeout { changed = true; return true }
                return false
            case .denied:
                return age > timeout + 30
            case .approved(_, let clientID):
                // The requester has a little longer than the owner had to collect.
                if age > timeout + 30 { registry.revoke(id: clientID); changed = true; return true }
                return false
            }
        }
        for key in recent.keys {
            recent[key] = recent[key]?.filter { now.timeIntervalSince($0) < Self.rateWindow }
            if recent[key]?.isEmpty == true { recent[key] = nil }
        }
        return changed
    }

    private func notify() {
        let handler = lock.withLock { onChange }
        handler?()
    }
}
