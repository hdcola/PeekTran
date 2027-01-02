import Foundation
import Security
import Testing
@testable import PeekTranCore

/// Stands in for the login keychain item, including an item made by an earlier build.
private final class FakeKeychainItem: KeychainItem, @unchecked Sendable {
    var data: Data?
    /// macOS would show its password dialog for a read.
    var needsPrompt = false
    /// What the user answers in that dialog.
    var userAllows = true
    var refusesDelete = false
    var updateStatus: OSStatus = errSecSuccess
    var cleared = false
    private(set) var reads: [Bool] = []
    private(set) var adds = 0

    init(_ key: String? = nil) { data = key.map { Data($0.utf8) } }

    func exists() -> Bool { data != nil && !cleared }
    func read(allowingPrompt: Bool) -> (status: OSStatus, data: Data?) {
        reads.append(allowingPrompt)
        guard let data else { return (errSecItemNotFound, nil) }
        if needsPrompt {
            guard allowingPrompt else { return (errSecAuthFailed, nil) }
            guard userAllows else { return (errSecUserCanceled, nil) }
        }
        return (errSecSuccess, data)
    }
    func update(_ new: Data) -> OSStatus {
        guard data != nil else { return errSecItemNotFound }
        if updateStatus == errSecSuccess { data = new; cleared = false }
        return updateStatus
    }
    func add(_ new: Data) -> OSStatus { adds += 1; data = new; return errSecSuccess }
    func delete() -> OSStatus {
        if refusesDelete { return errSecInvalidOwnerEdit }
        data = nil
        return errSecSuccess
    }
    func markCleared() -> OSStatus { data = Data("cleared".utf8); cleared = true; return errSecSuccess }
}

private final class Counter: @unchecked Sendable { var value = 0 }

@Suite("Keychain credential store")
struct APICredentialStoreTests {
    private func make(_ item: FakeKeychainItem, confirm: Bool = true) -> (KeychainAPICredentialStore, Counter) {
        let shown = Counter()
        return (KeychainAPICredentialStore(item: item) { shown.value += 1; return confirm }, shown)
    }

    @Test("asking whether a key exists never reads it")
    func existence() {
        let item = FakeKeychainItem("sk-1")
        item.needsPrompt = true
        let (store, shown) = make(item)
        #expect(store.hasAPIKey)
        #expect(item.reads.isEmpty)
        #expect(shown.value == 0)
    }

    @Test("a readable key needs no notice and is read once")
    func silentRead() throws {
        let item = FakeKeychainItem("sk-1")
        let (store, shown) = make(item)
        #expect(try store.apiKey() == "sk-1")
        #expect(try store.apiKey() == "sk-1")
        #expect(item.reads == [false])
        #expect(shown.value == 0)
    }

    @Test("the notice comes before the system dialog, and the answer is cached")
    func prompted() throws {
        let item = FakeKeychainItem("sk-1")
        item.needsPrompt = true
        let (store, shown) = make(item)
        #expect(try store.apiKey() == "sk-1")
        #expect(try store.apiKey() == "sk-1")
        #expect(item.reads == [false, true])
        #expect(shown.value == 1)
    }

    @Test("declining either dialog asks no more, keeps the key, and can be retried", arguments: [true, false])
    func declined(atSystemDialog: Bool) throws {
        let item = FakeKeychainItem("sk-1")
        item.needsPrompt = true
        item.userAllows = false
        let (store, shown) = make(item, confirm: atSystemDialog)
        #expect(throws: TranslationError.keyAccessDenied) { try store.apiKey() }
        let reads = item.reads.count
        #expect(throws: TranslationError.keyAccessDenied) { try store.apiKey() }
        #expect(item.reads.count == reads)
        #expect(shown.value == 1)
        #expect(store.isAccessDeclined)
        #expect(store.hasAPIKey)
        #expect(item.data == Data("sk-1".utf8))
        store.retryAccess()
        #expect(throws: TranslationError.keyAccessDenied) { try store.apiKey() }
        #expect(shown.value == 2)
    }

    @Test("saving updates in place, adds only when there is nothing, and lifts a refusal")
    func saving() throws {
        let item = FakeKeychainItem()
        let (store, _) = make(item)
        try store.setAPIKey("sk-1")
        try store.setAPIKey("sk-2")
        #expect(item.adds == 1)
        #expect(item.data == Data("sk-2".utf8))

        let old = FakeKeychainItem("sk-old")
        old.needsPrompt = true
        old.userAllows = false
        let (declined, _) = make(old)
        #expect(throws: TranslationError.keyAccessDenied) { try declined.apiKey() }
        try declined.setAPIKey("sk-new")
        #expect(!declined.isAccessDeclined)
        #expect(try declined.apiKey() == "sk-new")
    }

    @Test("a refused save is reported and keeps the old key")
    func saveFailure() {
        let item = FakeKeychainItem("sk-old")
        item.updateStatus = errSecUserCanceled
        let (store, _) = make(item)
        #expect(throws: APIKeySaveError.self) { try store.setAPIKey("sk-new") }
        #expect(item.data == Data("sk-old".utf8))
        #expect(item.adds == 0)
    }

    @Test("removing a key that cannot be deleted overwrites it")
    func removal() throws {
        let item = FakeKeychainItem("sk-1")
        item.refusesDelete = true
        let (store, _) = make(item)
        try store.setAPIKey(nil)
        #expect(!store.hasAPIKey)
        #expect(try store.apiKey() == nil)
        #expect(item.data != Data("sk-1".utf8))
    }

    @MainActor
    @Test("a declined key stops a remote service with a clear reason, not a local one")
    func provider() throws {
        let item = FakeKeychainItem("sk-1")
        item.needsPrompt = true
        item.userAllows = false
        let (store, _) = make(item)
        let configuration = CustomAPIConfiguration(defaults: makeTestDefaults(), credentials: store)
        configuration.settings.apply(preset: .deepSeek)
        #expect(configuration.isConfigured)
        #expect(item.reads.isEmpty)
        #expect(throws: TranslationError.keyAccessDenied) { try configuration.makeProvider().makeTranslator() }
        configuration.settings.apply(preset: .ollama)
        configuration.settings.model = "m"
        #expect(throws: Never.self) { try configuration.makeProvider().makeTranslator() }
    }

    @MainActor
    @Test("a failed save is shown to the user")
    func saveErrorPublished() {
        let item = FakeKeychainItem("sk-old")
        item.updateStatus = errSecUserCanceled
        let (store, _) = make(item)
        let configuration = CustomAPIConfiguration(defaults: makeTestDefaults(), credentials: store)
        #expect(!configuration.setAPIKey("sk-new"))
        #expect(configuration.keySaveError != nil)
        item.updateStatus = errSecSuccess
        #expect(configuration.setAPIKey("sk-new"))
        #expect(configuration.keySaveError == nil)
    }

    @MainActor
    @Test("a local service that wants the withheld key reports Keychain access, not a wrong key", arguments: [401, 403])
    func localRefusal(status: Int) async throws {
        let item = FakeKeychainItem("sk-1")
        item.needsPrompt = true
        item.userAllows = false
        let (store, _) = make(item)
        let configuration = CustomAPIConfiguration(
            defaults: makeTestDefaults(), credentials: store,
            transport: { _ in httpResponse(status, "{}") },
            streamTransport: { request in
                let refused = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
                return (AsyncThrowingStream { $0.finish() }, refused)
            })
        configuration.settings.apply(preset: .ollama)
        configuration.settings.model = "m"
        let translator = try configuration.makeProvider().makeTranslator()
        let request = TranslationRequest(text: "Hello", sourceCode: "en", targetCode: "fr")
        await #expect(throws: TranslationError.keyAccessDenied) { try await translator.translate(request) }
        await #expect(throws: TranslationError.keyAccessDenied) { try await translator.translateStreaming(request) { _ in } }
        #expect(await configuration.testConnection() == .failure(.keyAccessDenied))
        #expect(!configuration.keyRejected)
        #expect(await configuration.testVision() == .keyUnavailable)
    }

    @MainActor
    @Test("a local service without authentication still works when the key is withheld")
    func localWithoutKey() async throws {
        let item = FakeKeychainItem("sk-1")
        item.needsPrompt = true
        item.userAllows = false
        let (store, _) = make(item)
        let configuration = CustomAPIConfiguration(
            defaults: makeTestDefaults(), credentials: store,
            transport: { request in
                #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                return httpResponse(200, #"{"choices":[{"message":{"content":"OK"}}]}"#)
            })
        configuration.settings.apply(preset: .ollama)
        configuration.settings.model = "m"
        if case .failure(let error) = await configuration.testConnection() { Issue.record("\(error)") }
    }
}
