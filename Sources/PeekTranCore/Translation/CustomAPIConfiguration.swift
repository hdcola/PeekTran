import Combine
import Foundation

/// Observable owner of the custom API settings and key: Settings edits it,
/// `CustomAPITranslatorProvider` reads the persisted result. Saves on every
/// change, and runs the "test connection" check.
@MainActor
public final class CustomAPIConfiguration: ObservableObject {
    @Published public var settings: CustomAPISettings {
        didSet {
            guard settings != oldValue else { return }
            settings.save(to: defaults)
            // A different endpoint or model deserves a fresh verdict on the key.
            if settings.baseURL != oldValue.baseURL || settings.model != oldValue.model { keyRejected = false }
        }
    }
    /// The last test (or translation) was refused with 401/403.
    @Published public private(set) var keyRejected = false
    @Published public private(set) var hasAPIKey: Bool

    private let defaults: UserDefaults
    private let credentials: APICredentialStore
    private let transport: OpenAICompatibleTranslator.Transport
    private let streamTransport: OpenAICompatibleTranslator.StreamTransport?

    public init(
        defaults: UserDefaults = .standard,
        credentials: APICredentialStore = KeychainAPICredentialStore(),
        transport: @escaping OpenAICompatibleTranslator.Transport = OpenAICompatibleTranslator.urlSessionTransport,
        streamTransport: OpenAICompatibleTranslator.StreamTransport? = OpenAICompatibleTranslator.urlSessionStreamTransport
    ) {
        self.defaults = defaults
        self.credentials = credentials
        self.transport = transport
        self.streamTransport = streamTransport
        settings = CustomAPISettings.load(from: defaults)
        hasAPIKey = credentials.hasAPIKey
    }

    public var isConfigured: Bool { settings.isConfigured(hasAPIKey: hasAPIKey) }

    /// "Custom API · model" for the panel header, or a prompt to set up.
    public var summary: String {
        isConfigured
            ? String(localized: "Custom API · \(settings.model)")
            : String(localized: "Translation backend not set up")
    }

    public func setAPIKey(_ key: String?) {
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines)
        credentials.setAPIKey(trimmed)
        hasAPIKey = credentials.hasAPIKey
        keyRejected = false
    }

    /// The provider `SelectionTranslator` asks for a translator — it re-reads
    /// the persisted settings each time, so edits apply to the next translation.
    public func makeProvider() -> TextTranslatorProvider {
        nonisolated(unsafe) let defaults = defaults
        return CustomAPITranslatorProvider(
            settings: { CustomAPISettings.load(from: defaults) }, credentials: credentials, transport: transport,
            streamTransport: streamTransport)
    }

    /// Settings' test button. Returns the round trip time.
    public func testConnection() async -> Result<TimeInterval, TranslationError> {
        if settings.usesInsecureRemoteEndpoint { return .failure(.insecureEndpoint) }
        guard let base = settings.endpointBase, isConfigured else { return .failure(.notConfigured) }
        let translator = OpenAICompatibleTranslator(
            baseURL: base, model: settings.model.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey: credentials.apiKey(), extra: "", timeout: TimeInterval(settings.timeoutSeconds),
            transport: transport)
        do {
            let elapsed = try await translator.testConnection()
            keyRejected = false
            return .success(elapsed)
        } catch let error as TranslationError {
            keyRejected = error == .unauthorized
            return .failure(error)
        } catch {
            return .failure(.network)
        }
    }
}
