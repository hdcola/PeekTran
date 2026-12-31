import Foundation
import Testing
@testable import PeekTranCore

@Suite struct LocalModelPreloadTests {
    private func freshDefaults() -> UserDefaults {
        let suite = "org.hdcola.peektran.tests.preload.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test func preferenceIsOnByDefaultAndRemembersOff() {
        let defaults = freshDefaults()
        #expect(LocalModelPreloadPreference.isEnabled(in: defaults))
        defaults.set(false, forKey: LocalModelPreloadPreference.key)
        #expect(!LocalModelPreloadPreference.isEnabled(in: defaults))
    }

    @Test func keyUsesTheAppPrefix() {
        #expect(LocalModelPreloadPreference.key.hasPrefix("org.hdcola.peektran."))
    }

    @Test func preloadsOnlyForLocalModelUsersOrSharing() {
        func decide(_ kind: TranslationBackendKind, sharing: Bool, enabled: Bool = true, ready: Bool = true) -> Bool {
            LocalModelPreloadPreference.shouldPreload(enabled: enabled, kind: kind, sharing: sharing, modelReady: ready)
        }
        #expect(decide(.localModel, sharing: false))
        #expect(decide(.localModel, sharing: true))
        #expect(decide(.customAPI, sharing: true))
        #expect(decide(.appleTranslation, sharing: true))
        #expect(!decide(.customAPI, sharing: false))
        #expect(!decide(.appleTranslation, sharing: false))
    }

    @Test func neverPreloadsWhenOffOrModelMissing() {
        #expect(!LocalModelPreloadPreference.shouldPreload(enabled: false, kind: .localModel, sharing: true, modelReady: true))
        #expect(!LocalModelPreloadPreference.shouldPreload(enabled: true, kind: .localModel, sharing: true, modelReady: false))
    }

    @Test func preloadingAMissingFileIsSilentAndLeavesNothingLoaded() async {
        let runtime = LocalModelRuntime()
        let url = URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString).gguf")
        // Two overlapping preloads of a deleted model: no crash, no throw, nothing kept.
        async let first: Void = runtime.preload(url: url)
        async let second: Void = runtime.preload(url: url)
        _ = await (first, second)
        #expect(await !runtime.isLoaded)
        // A real translation afterwards still reports the real error.
        await #expect(throws: LocalModelError.self) { _ = try await runtime.translator(for: url) }
    }
}
