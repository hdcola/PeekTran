import CryptoKit
import Foundation

/// One person or machine allowed to use this Mac's shared model. Only a
/// SHA-256 of the token is stored: the token itself is shown once, when it is
/// created, and cannot be recovered afterwards (revoke it and make a new one).
public struct ShareClient: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var tokenHash: String
    /// The first characters of the token, to tell clients apart in the list.
    public var tokenHint: String
    public var createdAt: Date
    public var lastUsedAt: Date?
}

/// The list of clients and their tokens. Thread-safe: the server
/// authenticates from its own queues while Settings edits from the main actor.
public final class ShareClientRegistry: @unchecked Sendable {
    public static let defaultsKey = "org.hdcola.peektran.share.clients"
    public static let tokenPrefix = "ptk_"
    public static let maxNameLength = 40
    public static let maxClients = 50
    static let maxTokenLength = 200

    private let defaults: UserDefaults
    private let lock = NSLock()
    private var stored: [ShareClient]
    private var lastPersistedUse = Date.distantPast

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let clients = try? JSONDecoder().decode([ShareClient].self, from: data) {
            stored = clients
        } else {
            stored = []
        }
    }

    public var clients: [ShareClient] { lock.withLock { stored } }

    /// A single-line name of at most `maxNameLength` characters; empty means unusable.
    public static func sanitizedName(_ name: String) -> String {
        String(CustomAPISettings.singleLine(name).trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxNameLength))
    }

    /// Makes a client and returns it with its token — the only time the token
    /// is available. Returns nil for an empty name or when the list is full.
    public func create(name: String, now: Date = Date()) -> (client: ShareClient, token: String)? {
        let name = Self.sanitizedName(name)
        guard !name.isEmpty else { return nil }
        return lock.withLock {
            guard stored.count < Self.maxClients else { return nil }
            var bytes = [UInt8](repeating: 0, count: 32)
            for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255) }
            let token = Self.tokenPrefix + Data(bytes).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            let client = ShareClient(
                id: UUID(), name: name, tokenHash: Self.hash(token), tokenHint: String(token.prefix(Self.tokenPrefix.count + 4)),
                createdAt: now, lastUsedAt: nil)
            stored.append(client)
            persistLocked()
            return (client, token)
        }
    }

    public func revoke(id: UUID) {
        lock.withLock {
            stored.removeAll { $0.id == id }
            persistLocked()
        }
    }

    public func rename(id: UUID, to name: String) {
        let name = Self.sanitizedName(name)
        guard !name.isEmpty else { return }
        lock.withLock {
            guard let index = stored.firstIndex(where: { $0.id == id }) else { return }
            stored[index].name = name
            persistLocked()
        }
    }

    /// The client a token belongs to, or nil. Compares against every stored
    /// hash without stopping at the first match, so timing says nothing about
    /// which entry (if any) matched.
    public func authenticate(token: String, now: Date = Date()) -> ShareClient? {
        guard !token.isEmpty, token.utf8.count <= Self.maxTokenLength else { return nil }
        let presented = Self.hash(token)
        return lock.withLock {
            var found: Int?
            for (index, client) in stored.enumerated() where Self.constantTimeEqual(client.tokenHash, presented) {
                found = index
            }
            guard let index = found else { return nil }
            stored[index].lastUsedAt = now
            // lastUsedAt is bookkeeping: write it at most once a minute.
            if now.timeIntervalSince(lastPersistedUse) > 60 {
                lastPersistedUse = now
                persistLocked()
            }
            return stored[index]
        }
    }

    static func hash(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var difference: UInt8 = 0
        for index in x.indices { difference |= x[index] ^ y[index] }
        return difference == 0
    }

    private func persistLocked() {
        if let data = try? JSONEncoder().encode(stored) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}
