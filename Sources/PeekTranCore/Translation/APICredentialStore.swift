import Foundation
import Security

/// Where the API key (or a shared node's token) lives. Never UserDefaults.
public protocol APICredentialStore: Sendable {
    /// Whether a key is saved. Never reads the secret, so macOS never asks for a password.
    func containsKey() -> Bool
    /// The saved key, or nil when there is none. macOS may ask the user first;
    /// throws `TranslationError.keyAccessDenied` when they say no.
    func apiKey() throws -> String?
    /// Saves `key`, or removes the saved one (nil or empty). Throws `APIKeySaveError`.
    func setAPIKey(_ key: String?) throws
    /// The user declined and has not asked to try again.
    var isAccessDeclined: Bool { get }
    /// An explicit user action: a declined question may be asked again.
    func retryAccess()
    /// Calls `handler` when `isAccessDeclined` changes.
    func onAccessChange(_ handler: @escaping @Sendable () -> Void)
}

public extension APICredentialStore {
    var hasAPIKey: Bool { containsKey() }
    var isAccessDeclined: Bool { false }
    func retryAccess() {}
    func onAccessChange(_ handler: @escaping @Sendable () -> Void) {}
}

/// The Keychain refused to save or remove the key.
public struct APIKeySaveError: Error, Equatable, LocalizedError {
    public let reason: String
    public init(reason: String) { self.reason = reason }
    public var errorDescription: String? { reason }
}

/// The one Keychain item, as the calls the store makes on it (faked in tests).
public protocol KeychainItem: Sendable {
    /// Reads attributes only, which macOS answers without asking.
    func exists() -> Bool
    /// With `allowingPrompt` false, fails instead of showing the system's password dialog.
    func read(allowingPrompt: Bool) -> (status: OSStatus, data: Data?)
    func update(_ data: Data) -> OSStatus
    func add(_ data: Data) -> OSStatus
    func delete() -> OSStatus
    /// Overwrites the secret and marks the item as holding no key.
    func markCleared() -> OSStatus
}

/// The macOS Keychain, one generic-password item.
///
/// A self-signed app has no Team ID, so the login keychain remembers which
/// build may read an item: after an update macOS asks for the password again.
/// The secret is therefore read only when a request needs it, once per run.
public final class KeychainAPICredentialStore: APICredentialStore, @unchecked Sendable {
    private let item: KeychainItem
    private let confirmPrompt: @Sendable () -> Bool
    private let lock = NSLock()
    private var cached: String?
    private var declined = false
    private var asking = false
    private var accessChanged: (@Sendable () -> Void)?

    /// `confirmPrompt` is shown before macOS asks for the password; false means "not now".
    public init(item: KeychainItem = SystemKeychainItem(), confirmPrompt: @escaping @Sendable () -> Bool = { true }) {
        self.item = item
        self.confirmPrompt = confirmPrompt
    }

    public var isAccessDeclined: Bool { lock.withLock { declined } }

    public func onAccessChange(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { accessChanged = handler }
    }

    public func retryAccess() { setDeclined(false) }

    public func containsKey() -> Bool {
        lock.withLock { cached != nil } || item.exists()
    }

    public func apiKey() throws -> String? {
        // Not locked while a dialog is up: its run loop can bring another caller here.
        let known: String?? = try lock.withLock {
            if let cached { return .some(cached) }
            if declined { throw TranslationError.keyAccessDenied }
            if asking { throw TranslationError.keyAccessPending }
            guard item.exists() else { return .some(nil) }
            let silent = item.read(allowingPrompt: false)
            if silent.status == errSecSuccess { return .some(remember(silent.data)) }
            if silent.status == errSecItemNotFound { return .some(nil) }
            asking = true
            return nil
        }
        if let known { return known }
        defer { lock.withLock { asking = false } }
        if confirmPrompt() {
            let answer = item.read(allowingPrompt: true)
            if answer.status == errSecSuccess { return lock.withLock { remember(answer.data) } }
        }
        setDeclined(true)
        throw TranslationError.keyAccessDenied
    }

    public func setAPIKey(_ key: String?) throws {
        guard let key, !key.isEmpty else { return try remove() }
        let data = Data(key.utf8)
        // Update first: it keeps the item, and after an update of the app it
        // hands it to this build, where delete-and-add fails.
        var status = item.update(data)
        if status == errSecItemNotFound { status = item.add(data) }
        guard status == errSecSuccess else { throw Self.error(status) }
        lock.withLock { cached = key }
        setDeclined(false)
    }

    private func remove() throws {
        var status = item.delete()
        // An item made by an earlier build may refuse to be deleted; overwriting it still removes the key.
        if status != errSecSuccess, status != errSecItemNotFound { status = item.markCleared() }
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.error(status) }
        lock.withLock { cached = nil }
        setDeclined(false)
    }

    /// Call with the lock held.
    private func remember(_ data: Data?) -> String? {
        cached = data.flatMap { String(data: $0, encoding: .utf8) }
        return cached
    }

    private func setDeclined(_ value: Bool) {
        let handler: (@Sendable () -> Void)? = lock.withLock {
            guard declined != value else { return nil }
            declined = value
            return accessChanged
        }
        handler?()
    }

    private static func error(_ status: OSStatus) -> APIKeySaveError {
        APIKeySaveError(reason: SecCopyErrorMessageString(status, nil) as String? ?? "\(status)")
    }
}

/// The real item in the login keychain.
public struct SystemKeychainItem: KeychainItem {
    private static let clearedMark = "cleared"
    private let service: String
    private let account = "custom-api-key"

    public init(service: String = "org.hdcola.peektran.api") {
        self.service = service
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private var isCleared: Bool? {
        var request = query
        request[kSecReturnAttributes as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &found) == errSecSuccess,
              let attributes = found as? [String: Any]
        else { return nil }
        return attributes[kSecAttrComment as String] as? String == Self.clearedMark
    }

    public func exists() -> Bool { isCleared == false }

    public func read(allowingPrompt: Bool) -> (status: OSStatus, data: Data?) {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        // `kSecUseAuthenticationUI` does not cover the login keychain's
        // password dialog; this process-wide switch does.
        var wasAllowed: DarwinBoolean = true
        if !allowingPrompt {
            SecKeychainGetUserInteractionAllowed(&wasAllowed)
            SecKeychainSetUserInteractionAllowed(false)
        }
        defer { if !allowingPrompt { SecKeychainSetUserInteractionAllowed(wasAllowed.boolValue) } }
        let status = SecItemCopyMatching(request as CFDictionary, &found)
        return (status, found as? Data)
    }

    public func update(_ data: Data) -> OSStatus {
        var changes: [String: Any] = [kSecValueData as String: data]
        if isCleared == true { changes[kSecAttrComment as String] = "" }
        return SecItemUpdate(query as CFDictionary, changes as CFDictionary)
    }

    public func add(_ data: Data) -> OSStatus {
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        return SecItemAdd(add as CFDictionary, nil)
    }

    public func delete() -> OSStatus { SecItemDelete(query as CFDictionary) }

    public func markCleared() -> OSStatus {
        SecItemUpdate(query as CFDictionary, [
            kSecValueData as String: Data(Self.clearedMark.utf8), kSecAttrComment as String: Self.clearedMark,
        ] as CFDictionary)
    }
}

/// For tests.
public final class InMemoryAPICredentialStore: APICredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var key: String?

    public init(key: String? = nil) { self.key = key }

    public func containsKey() -> Bool { lock.withLock { !(key ?? "").isEmpty } }
    public func apiKey() -> String? { lock.withLock { key } }
    public func setAPIKey(_ key: String?) { lock.withLock { self.key = key } }
}
