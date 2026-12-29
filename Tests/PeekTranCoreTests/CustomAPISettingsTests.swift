import Foundation
import Testing
@testable import PeekTranCore

@Suite("CustomAPISettings")
struct CustomAPISettingsTests {
    @Test("defaults to OpenAI's preset and round-trips through UserDefaults")
    func roundTrip() {
        let defaults = makeTestDefaults()
        #expect(CustomAPISettings.load(from: defaults) == CustomAPISettings())

        var settings = CustomAPISettings()
        settings.apply(preset: .custom)
        settings.baseURL = "https://llm.example.com/v1"
        settings.model = "my-model"
        settings.extra = "formal"
        settings.timeoutSeconds = 45
        settings.hasAcknowledgedPrivacy = true
        settings.save(to: defaults)
        #expect(CustomAPISettings.load(from: defaults) == settings)
    }

    @Test("picking a preset fills Base URL and model; custom keeps what is typed")
    func presets() {
        var settings = CustomAPISettings()
        settings.apply(preset: .deepSeek)
        #expect(settings.baseURL == "https://api.deepseek.com/v1")
        #expect(settings.model == "deepseek-chat")
        settings.model = "deepseek-reasoner"
        settings.apply(preset: .custom)
        #expect(settings.preset == .custom)
        #expect(settings.baseURL == "https://api.deepseek.com/v1")
        #expect(settings.model == "deepseek-reasoner")
    }

    @Test("the model is kept to a single line")
    func singleLineModel() {
        var settings = CustomAPISettings()
        settings.model = "gpt-4o\ngpt-4o\n"
        #expect(settings.model == "gpt-4o")
        #expect(CustomAPISettings.singleLine("a") == "a")
        #expect(CustomAPISettings.singleLine("\n\n") == "")
    }

    @Test("timeout is clamped into its range, also when loaded")
    func timeoutClamp() {
        var settings = CustomAPISettings()
        settings.timeoutSeconds = 1
        #expect(settings.timeoutSeconds == CustomAPISettings.timeoutRange.lowerBound)
        settings.timeoutSeconds = 9999
        #expect(settings.timeoutSeconds == CustomAPISettings.timeoutRange.upperBound)
        let defaults = makeTestDefaults()
        defaults.set(0, forKey: CustomAPISettings.timeoutKey)
        #expect(CustomAPISettings.load(from: defaults).timeoutSeconds == CustomAPISettings.timeoutRange.lowerBound)
    }

    @Test("extra instructions are truncated when loaded")
    func extraTruncated() {
        let defaults = makeTestDefaults()
        defaults.set(String(repeating: "a", count: 900), forKey: CustomAPISettings.extraKey)
        #expect(CustomAPISettings.load(from: defaults).extra.count == CustomAPISettings.maxExtraLength)
    }

    @Test("only http(s) URLs with a host are valid endpoints")
    func endpoint() {
        var settings = CustomAPISettings()
        for bad in ["", "api.openai.com/v1", "ftp://x.test/v1", "https://", "not a url"] {
            settings.baseURL = bad
            #expect(settings.endpointBase == nil, "\(bad)")
        }
        settings.baseURL = "  https://api.test/v1  "
        #expect(settings.endpointBase?.host == "api.test")
    }

    @Test("a key is required unless the endpoint is on this Mac")
    func configured() {
        var settings = CustomAPISettings()
        #expect(settings.isConfigured(hasAPIKey: true))
        #expect(!settings.isConfigured(hasAPIKey: false))
        settings.model = "  "
        #expect(!settings.isConfigured(hasAPIKey: true))
        settings.apply(preset: .ollama)
        #expect(settings.isLocalEndpoint)
        #expect(settings.isConfigured(hasAPIKey: false))
        settings.baseURL = ""
        #expect(!settings.isConfigured(hasAPIKey: true))
    }

    @Test("plain http is refused for public hosts, allowed for this Mac and private networks")
    func insecure() {
        var settings = CustomAPISettings()
        func insecure(_ url: String) -> Bool { settings.baseURL = url; return settings.usesInsecureRemoteEndpoint }
        #expect(insecure("http://api.example.com/v1"))
        #expect(insecure("http://8.8.8.8:8080/v1"))
        #expect(insecure("http://100.128.0.1/v1"))
        #expect(!insecure("https://api.example.com/v1"))
        #expect(!insecure("http://localhost:11434/v1"))
        #expect(!insecure("http://192.168.1.20:8080/v1"))
        #expect(!insecure("http://100.101.102.103:8080/v1"))
        #expect(!insecure("http://my-mac.tail1234.ts.net:8080/v1"))
        #expect(!insecure("not a url"))
        settings.baseURL = "http://192.168.1.20:8080/v1"
        #expect(settings.usesPlainHTTPOnPrivateNetwork)
        settings.baseURL = "https://192.168.1.20/v1"
        #expect(!settings.usesPlainHTTPOnPrivateNetwork)
    }

    @Test("an insecure endpoint never counts as configured")
    func insecureIsNotConfigured() {
        var settings = CustomAPISettings()
        settings.baseURL = "http://api.example.com/v1"
        #expect(!settings.isConfigured(hasAPIKey: true))
        settings.baseURL = "http://192.168.1.20:8080/v1"
        #expect(settings.isConfigured(hasAPIKey: true))
    }
}

@MainActor
@Suite("CustomAPIConfiguration")
struct CustomAPIConfigurationTests {
    private func make(key: String? = nil, transport: @escaping OpenAICompatibleTranslator.Transport = { _ in httpResponse(200, "{}") })
        -> (CustomAPIConfiguration, InMemoryAPICredentialStore, UserDefaults) {
        let defaults = makeTestDefaults()
        let store = InMemoryAPICredentialStore(key: key)
        return (CustomAPIConfiguration(defaults: defaults, credentials: store, transport: transport), store, defaults)
    }

    @Test("edits are persisted immediately")
    func persists() {
        let (configuration, _, defaults) = make()
        configuration.settings.apply(preset: .deepSeek)
        #expect(CustomAPISettings.load(from: defaults).baseURL == "https://api.deepseek.com/v1")
    }

    @Test("the key lives in the credential store, never in defaults")
    func keyStorage() {
        let (configuration, store, defaults) = make()
        #expect(!configuration.isConfigured)
        configuration.setAPIKey("  sk-secret \n")
        #expect(store.apiKey() == "sk-secret")
        #expect(configuration.hasAPIKey)
        #expect(configuration.isConfigured)
        #expect(!defaults.dictionaryRepresentation().values.contains { ($0 as? String)?.contains("sk-secret") == true })
        configuration.setAPIKey(nil)
        #expect(!configuration.hasAPIKey)
        #expect(!configuration.isConfigured)
    }

    @Test("the provider reads the latest settings and key")
    func provider() throws {
        let (configuration, _, _) = make()
        let provider = configuration.makeProvider()
        #expect(throws: TranslationError.notConfigured) { try provider.makeTranslator() }
        configuration.setAPIKey("sk-1")
        #expect(throws: Never.self) { try provider.makeTranslator() }
        configuration.settings.baseURL = "garbage"
        #expect(throws: TranslationError.notConfigured) { try provider.makeTranslator() }
    }

    @Test("test connection succeeds, and flags a rejected key until it changes")
    func testConnection() async {
        let (ok, _, _) = make(key: "sk-1", transport: { _ in httpResponse(200, #"{"choices":[{"message":{"content":"OK"}}]}"#) })
        if case .failure = await ok.testConnection() { Issue.record("expected success") }
        #expect(!ok.keyRejected)

        let (rejected, _, _) = make(key: "sk-bad", transport: { _ in httpResponse(401, "{}") })
        let result = await rejected.testConnection()
        #expect(result == .failure(.unauthorized))
        #expect(rejected.keyRejected)
        rejected.setAPIKey("sk-new")
        #expect(!rejected.keyRejected)
    }

    @Test("test connection and the provider refuse plain http to a public host without any request")
    func insecureEndpointRefused() async {
        let (configuration, _, _) = make(key: "sk-1", transport: { _ in Issue.record("no request expected"); return httpResponse(200, "{}") })
        configuration.settings.baseURL = "http://api.example.com/v1"
        #expect(await configuration.testConnection() == .failure(.insecureEndpoint))
        #expect(throws: TranslationError.insecureEndpoint) { try configuration.makeProvider().makeTranslator() }
    }

    @Test("test connection refuses an unfinished setup without any request")
    func testConnectionNotConfigured() async {
        let (configuration, _, _) = make(transport: { _ in Issue.record("no request expected"); return httpResponse(200, "{}") })
        #expect(await configuration.testConnection() == .failure(.notConfigured))
    }
}
