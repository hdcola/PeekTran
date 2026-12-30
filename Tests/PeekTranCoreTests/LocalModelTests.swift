import Foundation
import Testing
@testable import PeekTranCore

@Suite struct HYMT3LanguageTests {
    @Test func mapsEveryCatalogLanguageToAModelCardName() {
        // The whole quick-pick list is covered: no silent fallback to Chinese.
        for option in LanguageCatalog.common {
            let language = HYMT3Language.from(code: option.code)
            #expect(!language.englishName.isEmpty, "\(option.code)")
            #expect(!language.chineseName.isEmpty, "\(option.code)")
            // A fallback name is the same string on both sides; a table entry never is.
            #expect(language.chineseName != language.englishName, "\(option.code) fell back to a system name")
        }
    }

    @Test func mapsKnownCodesRegardlessOfRegion() {
        #expect(HYMT3Language.from(code: "fr-FR").englishName == "French")
        #expect(HYMT3Language.from(code: "fr").chineseName == "法语")
        #expect(HYMT3Language.from(code: "en-GB").englishName == "English")
        #expect(HYMT3Language.from(code: "pt-PT").englishName == "Portuguese")
        #expect(HYMT3Language.from(code: "ko-KR").englishName == "Korean")
    }

    @Test func chineseVariantsAreChinese() {
        #expect(HYMT3Language.from(code: "zh-CN") == HYMT3Language(englishName: "Chinese", chineseName: "中文", isChinese: true))
        #expect(HYMT3Language.from(code: "zh-TW").chineseName == "繁体中文")
        #expect(HYMT3Language.from(code: "zh-Hant").chineseName == "繁体中文")
        #expect(HYMT3Language.from(code: "yue-CN").chineseName == "粤语")
        #expect(HYMT3Language.from(code: "yue-CN").isChinese)
        #expect(!HYMT3Language.from(code: "en-US").isChinese)
    }

    @Test func languagesNewInHyMT3AreInTheTable() {
        let sv = HYMT3Language.from(code: "sv-SE")
        #expect(sv == HYMT3Language(englishName: "Swedish", chineseName: "瑞典语", isChinese: false))
        #expect(HYMT3Language.from(code: "el").chineseName == "希腊语")
        #expect(HYMT3Language.from(code: "sw-KE").englishName == "Swahili")
    }

    @Test func unknownCodeFallsBackToTheSystemEnglishName() {
        let name = HYMT3Language.from(code: "xx-XX")
        #expect(name.englishName == name.chineseName)
    }
}

@Suite struct LocalModelCatalogTests {
    @Test func listsQ4AndQ8WithURLAndSHA256() {
        #expect(LocalModelCatalog.variants.map(\.quantization) == ["Q4_K_M", "Q8_0"])
        for variant in LocalModelCatalog.variants {
            #expect(variant.downloadURL?.host == "huggingface.co")
            #expect(variant.downloadURL?.path.hasSuffix(".gguf") == true)
            #expect(variant.sha256?.count == 64)
            #expect(variant.sha256?.allSatisfy(\.isHexDigit) == true)
            #expect(variant.approximateSizeMB > 1000)
        }
    }

    @Test func idsAreUniqueAndLookupWorks() {
        let ids = LocalModelCatalog.variants.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(LocalModelCatalog.variant(id: "hymt3-1.8b-q8_0")?.quantization == "Q8_0")
        #expect(LocalModelCatalog.variant(id: "nope") == nil)
        #expect(LocalModelCatalog.defaultVariant.quantization == "Q4_K_M")
    }

    @Test func legacyVariantsAreNotDownloadableAndNeverCollideWithCurrentOnes() {
        let current = Set(LocalModelCatalog.variants.map(\.id))
        for legacy in LocalModelCatalog.legacyVariants {
            #expect(!current.contains(legacy.id))
            #expect(legacy.downloadURL == nil)
            #expect(LocalModelCatalog.variant(id: legacy.id) == nil)
        }
        #expect(LocalModelCatalog.replacement(forLegacyID: "hymt15-1.8b-q8_0")?.id == "hymt3-1.8b-q8_0")
        #expect(LocalModelCatalog.replacement(forLegacyID: "hymt15-1.8b-q4_k_m")?.id == "hymt3-1.8b-q4_k_m")
        #expect(LocalModelCatalog.replacement(forLegacyID: "hymt3-1.8b-q8_0") == nil)
    }
}

@MainActor
@Suite struct TranslationBackendConfigurationTests {
    private func makeConfiguration(
        defaults: UserDefaults, cacheDirectory: URL? = nil
    ) -> (TranslationBackendConfiguration, ModelDownloadManager) {
        let dir = cacheDirectory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("BackendConfigTests-\(UUID().uuidString)", isDirectory: true)
        let downloads = ModelDownloadManager(cacheDirectory: dir)
        let credentials = InMemoryAPICredentialStore(key: nil)
        let custom = CustomAPIConfiguration(defaults: defaults, credentials: credentials)
        return (TranslationBackendConfiguration(defaults: defaults, customAPI: custom, downloads: downloads), downloads)
    }

    @Test func freshInstallDefaultsToTheLocalModel() {
        let (configuration, _) = makeConfiguration(defaults: makeTestDefaults())
        #expect(configuration.kind == .localModel)
        #expect(configuration.localVariant.id == LocalModelCatalog.defaultVariant.id)
        #expect(!configuration.isConfigured)
    }

    @Test func anExistingCustomAPISetupKeepsTheCustomAPIBackend() {
        let defaults = makeTestDefaults()
        defaults.set("https://api.example.com/v1", forKey: CustomAPISettings.baseURLKey)
        let (configuration, _) = makeConfiguration(defaults: defaults)
        #expect(configuration.kind == .customAPI)
    }

    @Test func choiceAndVariantPersist() {
        let defaults = makeTestDefaults()
        let (first, _) = makeConfiguration(defaults: defaults)
        first.kind = .customAPI
        first.selectLocalVariant(LocalModelCatalog.variants[1])
        let (second, _) = makeConfiguration(defaults: defaults)
        #expect(second.kind == .customAPI)
        #expect(second.localVariant.id == LocalModelCatalog.variants[1].id)
        #expect(defaults.string(forKey: "org.hdcola.peektran.backend.kind") == "customAPI")
    }

    @Test func aStaleVariantIDFallsBackToTheDefault() {
        let defaults = makeTestDefaults()
        defaults.set("gone", forKey: TranslationBackendSettings.variantKey)
        let (configuration, _) = makeConfiguration(defaults: defaults)
        #expect(configuration.localVariant.id == LocalModelCatalog.defaultVariant.id)
    }

    @Test func aSavedHYMT15ChoiceCarriesOverToTheSameQuantization() {
        let defaults = makeTestDefaults()
        defaults.set("hymt15-1.8b-q8_0", forKey: TranslationBackendSettings.variantKey)
        let (configuration, _) = makeConfiguration(defaults: defaults)
        #expect(configuration.localVariant.id == "hymt3-1.8b-q8_0")
    }

    @Test func anOldModelOnDiskIsListedNeverDeletedAndTriggersTheDownloadNotice() throws {
        let (configuration, downloads) = makeConfiguration(defaults: makeTestDefaults())
        // Nothing on disk: no notice (a fresh install just sees "not downloaded").
        #expect(configuration.legacyModelsOnDisk.isEmpty)
        #expect(!configuration.needsNewModelDownload)

        let legacy = LocalModelCatalog.legacyVariants[0]
        let legacyURL = downloads.localURL(for: legacy)
        FileManager.default.createFile(atPath: legacyURL.path, contents: Data([1]))
        // Creating the manager again (an app launch) must not remove it.
        let relaunched = ModelDownloadManager(cacheDirectory: legacyURL.deletingLastPathComponent())
        #expect(relaunched.isDownloaded(legacy))

        #expect(configuration.legacyModelsOnDisk.map(\.id) == [legacy.id])
        #expect(configuration.needsNewModelDownload)

        configuration.kind = .customAPI
        #expect(!configuration.needsNewModelDownload)
        configuration.kind = .localModel

        // Once the new model is downloaded the notice goes away, the old file stays.
        let newURL = downloads.localURL(for: configuration.localVariant)
        FileManager.default.createFile(atPath: newURL.path, contents: Data([1]))
        #expect(!configuration.needsNewModelDownload)
        #expect(FileManager.default.fileExists(atPath: legacyURL.path))

        // The user can delete the old one from the library.
        try downloads.deleteCachedModel(for: legacy)
        #expect(configuration.legacyModelsOnDisk.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: legacyURL.path))
    }

    @Test func localModelIsReadyOnlyOnceDownloaded() throws {
        let (configuration, downloads) = makeConfiguration(defaults: makeTestDefaults())
        #expect(!configuration.isConfigured)
        #expect(configuration.summary == "Translation backend not set up")
        let url = downloads.localURL(for: configuration.localVariant)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: Data([1]))
        #expect(configuration.isConfigured)
        #expect(configuration.summary.contains("HY-MT3"))
    }

    @Test func routerThrowsModelNotDownloadedForAnEmptyLocalBackend() {
        let (configuration, _) = makeConfiguration(defaults: makeTestDefaults())
        let provider = configuration.makeProvider()
        #expect(throws: TranslationError.modelNotDownloaded) { try provider.makeTranslator() }
    }

    @Test func routerHandsOutTheLocalTranslatorOnceDownloaded() throws {
        let (configuration, downloads) = makeConfiguration(defaults: makeTestDefaults())
        let url = downloads.localURL(for: configuration.localVariant)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: Data([1]))
        #expect(try configuration.makeProvider().makeTranslator() is LocalModelTranslator)
    }

    @Test func routerFollowsTheCustomAPISettingWhenSwitched() {
        let (configuration, _) = makeConfiguration(defaults: makeTestDefaults())
        configuration.kind = .customAPI
        let provider = configuration.makeProvider()
        // The custom API is not set up yet in this fresh store.
        #expect(throws: TranslationError.notConfigured) { try provider.makeTranslator() }
    }
}

@Suite struct LocalModelRuntimeTests {
    @Test func aMissingModelFileSurfacesAsALocalModelError() async {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("no-such-\(UUID().uuidString).gguf")
        let translator = LocalModelTranslator(runtime: LocalModelRuntime(), modelURL: missing)
        // modelMissing is thrown by the loader; it is not a TranslationError.
        await #expect(throws: LocalModelError.self) {
            _ = try await translator.translate(TranslationRequest(text: "Hello", sourceCode: "en", targetCode: "zh-CN"))
        }
    }
}
