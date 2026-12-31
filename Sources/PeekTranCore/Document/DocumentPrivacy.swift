import Foundation

/// Where a document's text goes while it is translated.
public enum DocumentDestination: Equatable, Sendable {
    /// Stays on this Mac (local model, Apple Translation).
    case onDevice
    /// A service on this Mac or a private network (Ollama, a shared node).
    case privateNetwork(host: String)
    /// A service on the internet; the whole document is sent to it.
    case cloud(host: String)

    public var leavesPrivateNetwork: Bool {
        if case .cloud = self { return true }
        return false
    }
}

/// The services the user said "don't ask again" for, before a whole document
/// is sent to them.
public struct DocumentCloudConsent {
    public static let key = "org.hdcola.peektran.document.cloudConsentHosts"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func needsConfirmation(host: String) -> Bool {
        !(defaults.stringArray(forKey: Self.key) ?? []).contains(host.lowercased())
    }

    public func stopAsking(host: String) {
        var hosts = defaults.stringArray(forKey: Self.key) ?? []
        if !hosts.contains(host.lowercased()) { hosts.append(host.lowercased()) }
        defaults.set(hosts, forKey: Self.key)
    }
}

extension TranslationBackendConfiguration {
    /// Where document text goes with the backend as configured now.
    public var documentDestination: DocumentDestination {
        switch settings.kind {
        case .localModel, .appleTranslation:
            return .onDevice
        case .customAPI:
            let host = customAPI.settings.endpointBase?.host ?? customAPI.settings.baseURL
            return EndpointSecurity.isPrivateHost(host) ? .privateNetwork(host: host) : .cloud(host: host)
        }
    }

    /// What a stored translation depends on besides the text: another backend
    /// or model must not reuse it.
    public var documentBackendIdentity: String {
        switch settings.kind {
        case .localModel: return "local:\(settings.localVariantID)"
        case .appleTranslation: return "apple"
        case .customAPI: return "api:\(customAPI.settings.baseURL)|\(customAPI.settings.model)"
        }
    }

    /// Requests in flight at once: the local model and a shared node answer
    /// one at a time; Apple Translation is used one string at a time.
    public var documentMaxConcurrency: Int {
        if case .cloud = documentDestination { return 2 }
        return 1
    }
}
