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
    /// Bumped after each vision test so views that show its result refresh.
    @Published public private(set) var visionTestRevision = 0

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

    /// Settings' "Test vision" button: sends a generated picture with a random word and checks the answer. A pass
    /// or a definite no (wrong answer, picture refused) is remembered for this Base URL and model, which is what
    /// "Auto" follows; a network or key problem says nothing about the model and is not remembered.
    public func testVision() async -> OpenAICompatibleVisionAnalyzer.TestOutcome {
        if settings.usesInsecureRemoteEndpoint { return .networkError }
        guard let base = settings.endpointBase, isConfigured else { return .otherError }
        let analyzer = OpenAICompatibleVisionAnalyzer(
            baseURL: base, model: settings.model.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey: credentials.apiKey(), timeout: TimeInterval(settings.timeoutSeconds), transport: transport)
        let outcome = await analyzer.testVision()
        let memory = VisionTestMemory(defaults: defaults)
        switch outcome {
        case .passed: memory.record(true, baseURL: settings.baseURL, model: settings.model)
        case .wrongAnswer, .imageRejected: memory.record(false, baseURL: settings.baseURL, model: settings.model)
        case .unauthorized, .timeout, .networkError, .otherError: break
        }
        visionTestRevision += 1
        return outcome
    }

    /// Whether layout-preserving translation may use the configured model now.
    /// The page analyzer and the page translator for layout-preserving translation, on this Base URL, model and key.
    public func makeLayoutClients() -> (analyzer: PageLayoutAnalyzer, translator: PageBatchTranslator)? {
        guard !settings.usesInsecureRemoteEndpoint, let base = settings.endpointBase, isConfigured else { return nil }
        let model = settings.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let timeout = TimeInterval(settings.timeoutSeconds)
        return (OpenAICompatibleVisionAnalyzer(baseURL: base, model: model, apiKey: credentials.apiKey(), timeout: timeout, transport: transport),
                OpenAICompatiblePageTranslator(baseURL: base, model: model, apiKey: credentials.apiKey(), timeout: timeout, transport: transport))
    }

    public var canReadImages: Bool { settings.canReadImages(memory: VisionTestMemory(defaults: defaults)) }

    /// The last remembered test result for the configured model: nil if never tested.
    public var lastVisionTest: Bool? { VisionTestMemory(defaults: defaults).result(baseURL: settings.baseURL, model: settings.model) }
}
