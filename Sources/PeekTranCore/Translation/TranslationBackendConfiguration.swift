import Combine
import Foundation

/// Which backend is active and which local model it uses. Persisted in
/// `UserDefaults` under the `org.hdcola.peektran` prefix.
public struct TranslationBackendSettings: Equatable, Sendable {
    public static let kindKey = "org.hdcola.peektran.backend.kind"
    public static let variantKey = "org.hdcola.peektran.backend.localVariant"

    public var kind: TranslationBackendKind
    public var localVariantID: String

    public init(kind: TranslationBackendKind = .localModel, localVariantID: String = LocalModelCatalog.defaultVariant.id) {
        self.kind = kind
        self.localVariantID = localVariantID
    }

    /// A stale variant id (a catalog entry that no longer exists) falls back
    /// to the default instead of leaving the backend unusable.
    public var localVariant: ModelVariant {
        LocalModelCatalog.variant(id: localVariantID) ?? LocalModelCatalog.defaultVariant
    }

    public static func load(from defaults: UserDefaults = .standard) -> TranslationBackendSettings {
        var settings = TranslationBackendSettings()
        if let kind = defaults.string(forKey: kindKey).flatMap(TranslationBackendKind.init(rawValue:)) {
            settings.kind = kind
        } else if defaults.string(forKey: CustomAPISettings.baseURLKey) != nil {
            // An M1 user: they already set up a custom API before the choice existed.
            settings.kind = .customAPI
        }
        if let id = defaults.string(forKey: variantKey) {
            if LocalModelCatalog.variant(id: id) != nil {
                settings.localVariantID = id
            } else if let replacement = LocalModelCatalog.replacement(forLegacyID: id) {
                // An HY-MT1.5 user: keep their quantization choice on the new model.
                settings.localVariantID = replacement.id
            }
        }
        return settings
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(kind.rawValue, forKey: Self.kindKey)
        defaults.set(localVariantID, forKey: Self.variantKey)
    }
}

/// The user's choice of translation backend ("local model", "custom API" or "Apple Translation",
/// one at a time) and the owner of everything each needs. Settings and
/// onboarding edit it; `makeProvider()` hands `SelectionTranslator` a provider
/// that re-reads the choice on every translation.
@MainActor
public final class TranslationBackendConfiguration: ObservableObject {
    @Published public var settings: TranslationBackendSettings {
        didSet {
            guard settings != oldValue else { return }
            settings.save(to: defaults)
        }
    }

    public let customAPI: CustomAPIConfiguration
    public let downloads: ModelDownloadManager
    public let runtime: LocalModelRuntime

    private let defaults: UserDefaults
    private var observers: [AnyCancellable] = []

    public init(
        defaults: UserDefaults = .standard,
        customAPI: CustomAPIConfiguration? = nil,
        downloads: ModelDownloadManager? = nil,
        runtime: LocalModelRuntime = .shared
    ) {
        self.defaults = defaults
        self.customAPI = customAPI ?? CustomAPIConfiguration(defaults: defaults)
        self.downloads = downloads ?? ModelDownloadManager.shared
        self.runtime = runtime
        settings = TranslationBackendSettings.load(from: defaults)
        // Re-publish so views observing only this object redraw when the
        // custom API settings or a download changes.
        observers = [
            self.customAPI.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() },
            self.downloads.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() },
        ]
    }

    public var kind: TranslationBackendKind {
        get { settings.kind }
        set { settings.kind = newValue }
    }

    public var localVariant: ModelVariant { settings.localVariant }

    public var isLocalModelReady: Bool { downloads.isDownloaded(localVariant) }

    /// HY-MT1.5 files still on disk from earlier versions (never deleted silently).
    public var legacyModelsOnDisk: [ModelVariant] {
        LocalModelCatalog.legacyVariants.filter { downloads.isDownloaded($0) }
    }

    /// The local backend is selected, the new model is missing, and an old
    /// HY-MT1.5 copy is on disk: the user needs a clear nudge to download the new one.
    public var needsNewModelDownload: Bool {
        settings.kind == .localModel && !isLocalModelReady && !legacyModelsOnDisk.isEmpty
    }

    /// The active backend has everything it needs to translate.
    public var isConfigured: Bool {
        switch settings.kind {
        case .localModel: return isLocalModelReady
        case .customAPI: return customAPI.isConfigured
        // Nothing to set up: language packs are checked (and downloaded) per language pair.
        case .appleTranslation: return true
        }
    }

    /// "Local model · HY-MT3 1.8B (Q4_K_M)" / "Custom API · model" for the
    /// panel header and menu, or a prompt to set up.
    public var summary: String {
        guard isConfigured else { return String(localized: "Translation backend not set up") }
        switch settings.kind {
        case .localModel: return String(localized: "Local model · \(localVariant.displayName)")
        case .customAPI: return customAPI.summary
        case .appleTranslation: return String(localized: "Apple Translation")
        }
    }

    /// Makes `variant` the model the local backend uses.
    public func selectLocalVariant(_ variant: ModelVariant) {
        settings.localVariantID = variant.id
    }

    public func makeProvider() -> TextTranslatorProvider {
        BackendRouter(configuration: self, custom: customAPI.makeProvider())
    }

    /// Frees the local model's memory (used by Quit).
    public nonisolated static func unloadLocalModel() {
        LocalModelRuntime.unloadAllSync()
    }
}

/// Picks the translator for the persisted choice. `SelectionTranslator` asks
/// on the main actor, once per translation, so a settings change applies to
/// the very next one.
struct BackendRouter: TextTranslatorProvider, @unchecked Sendable {
    let configuration: TranslationBackendConfiguration
    let custom: TextTranslatorProvider

    func makeTranslator() throws -> TextTranslator {
        try MainActor.assumeIsolated {
            let settings = configuration.settings
            switch settings.kind {
            case .customAPI:
                return try custom.makeTranslator()
            case .appleTranslation:
                return AppleTranslationTranslator()
            case .localModel:
                let variant = settings.localVariant
                guard configuration.downloads.isDownloaded(variant) else {
                    throw TranslationError.modelNotDownloaded
                }
                return LocalModelTranslator(
                    runtime: configuration.runtime, modelURL: configuration.downloads.localURL(for: variant))
            }
        }
    }
}
