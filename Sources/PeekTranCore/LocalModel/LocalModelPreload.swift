import Foundation

/// "Load the local model ahead of the first translation" (Settings → Model
/// Library). On by default; it only ever applies to someone who uses the local
/// model on this Mac or shares it.
public enum LocalModelPreloadPreference {
    public static let key = "org.hdcola.peektran.localModel.preload"

    public static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }

    /// Whether a preload is worth its memory right now.
    /// - `sharing`: Model Sharing is on, so a remote request would load the model.
    public static func shouldPreload(
        enabled: Bool, kind: TranslationBackendKind, sharing: Bool, modelReady: Bool
    ) -> Bool {
        enabled && modelReady && (kind == .localModel || sharing)
    }
}

extension LocalModelRuntime {
    /// Starts loading `url` and returns when it is loaded, failed, or was
    /// replaced. A translation asking for the same model meanwhile joins this
    /// load instead of starting another. A failure is ignored here: the real
    /// translation hits it again and reports it to the user.
    public func preload(url: URL) async {
        guard let loaded = try? await translator(for: url) else { return }
        // The user switched to another model while this one loaded: the runtime
        // did not keep it, so free it rather than leave it resident until quit.
        if !isCurrent(loaded) { loaded.unload() }
    }
}

extension TranslationBackendConfiguration {
    /// Loads the local model in the background if the user's setup calls for it.
    /// Cheap to call repeatedly: an already loaded or loading model is reused.
    public func preloadLocalModelIfNeeded(sharing: Bool, defaults: UserDefaults = .standard) {
        guard LocalModelPreloadPreference.shouldPreload(
            enabled: LocalModelPreloadPreference.isEnabled(in: defaults),
            kind: kind, sharing: sharing, modelReady: isLocalModelReady
        ) else { return }
        let runtime = runtime
        let url = downloads.localURL(for: localVariant)
        Task.detached(priority: .utility) { await runtime.preload(url: url) }
    }
}
