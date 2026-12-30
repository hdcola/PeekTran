import Foundation
import Translation

/// Whether Apple's on-device Translation can translate one direction right now.
public enum AppleLanguageStatus: Equatable, Sendable {
    /// Both language packs are on this Mac.
    case installed
    /// Supported, but at least one language pack still has to be downloaded.
    case needsDownload
    /// Apple Translation does not offer this pair (or one side of it).
    case unsupported
}

/// What `AppleTranslationTranslator` needs from the Translation framework, so
/// tests can run without the system's language packs.
public protocol AppleTranslationEngine: Sendable {
    func status(from source: Locale.Language, to target: Locale.Language) async -> AppleLanguageStatus
    /// Translates with the installed language packs. Never shows UI.
    func translate(_ text: String, from source: Locale.Language, to target: Locale.Language) async throws -> String
}

/// Maps PeekTran's language tags (`LanguageCatalog`, `NLLanguageRecognizer`)
/// to the identifiers the Translation framework uses.
public enum AppleLanguageMapping {
    /// `zh-CN` → `zh-Hans`, `zh-TW` / `zh-HK` / `zh-Hant` → `zh-Hant`; every
    /// other tag is passed through (`pt-PT`, `en-US`, `ja-JP`, ...). Cantonese
    /// (`yue`) is passed through too and comes back unsupported from the system.
    public static func identifier(forCode code: String) -> String {
        let tag = code.replacingOccurrences(of: "_", with: "-")
        let lowered = tag.lowercased()
        if lowered.hasPrefix("zh") {
            if lowered.contains("hant") || lowered == "zh-tw" || lowered == "zh-hk" || lowered == "zh-mo" { return "zh-Hant" }
            return "zh-Hans"
        }
        return tag
    }

    public static func language(forCode code: String) -> Locale.Language {
        Locale.Language(identifier: identifier(forCode: code))
    }

    /// True when both tags are the same language for translation purposes (nothing to translate).
    static func isSame(_ lhs: String, _ rhs: String) -> Bool {
        language(forCode: lhs).minimalIdentifier == language(forCode: rhs).minimalIdentifier
    }
}

/// The "Apple Translation" backend: the Translation framework (macOS 26),
/// which runs on this Mac with language packs the system downloads.
///
/// It is not a streaming backend — the framework answers a whole string — so
/// `translateStreaming` keeps the protocol default (one update, then done).
/// It never downloads anything itself: a missing language pack is reported as
/// `TranslationError.appleLanguagePackMissing`, and Settings (which has a window
/// the system's download sheet can attach to) offers the download.
public struct AppleTranslationTranslator: TextTranslator {
    let engine: AppleTranslationEngine

    public init(engine: AppleTranslationEngine = SystemAppleTranslationEngine()) {
        self.engine = engine
    }

    public func translate(_ request: TranslationRequest) async throws -> String {
        // Direction is decided upstream (`SelectionLanguageDirection`); a text
        // whose language could not be detected cannot be given to Apple's
        // session, which needs an explicit source.
        guard let sourceCode = request.sourceCode else { throw TranslationError.appleCannotIdentifyLanguage }
        let targetCode = request.targetCode
        // Already in the target language (a manual target choice): nothing to do.
        if AppleLanguageMapping.isSame(sourceCode, targetCode) { return request.text }

        let source = AppleLanguageMapping.language(forCode: sourceCode)
        let target = AppleLanguageMapping.language(forCode: targetCode)
        switch await engine.status(from: source, to: target) {
        case .unsupported:
            throw TranslationError.appleUnsupportedPair(
                source: LanguageCatalog.localizedName(for: sourceCode), target: LanguageCatalog.localizedName(for: targetCode))
        case .needsDownload:
            throw TranslationError.appleLanguagePackMissing(
                source: LanguageCatalog.localizedName(for: sourceCode), target: LanguageCatalog.localizedName(for: targetCode))
        case .installed:
            break
        }
        do {
            let output = try await engine.translate(request.text, from: source, to: target)
            guard !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TranslationError.emptyResponse }
            return output
        } catch let error as TranslationError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Self.map(error, sourceCode: sourceCode, targetCode: targetCode)
        }
    }

    static func map(_ error: Error, sourceCode: String, targetCode: String) -> Error {
        let names = (source: LanguageCatalog.localizedName(for: sourceCode), target: LanguageCatalog.localizedName(for: targetCode))
        if Translation.TranslationError.notInstalled ~= error {
            return TranslationError.appleLanguagePackMissing(source: names.source, target: names.target)
        }
        if Translation.TranslationError.unsupportedSourceLanguage ~= error
            || Translation.TranslationError.unsupportedTargetLanguage ~= error
            || Translation.TranslationError.unsupportedLanguagePairing ~= error {
            return TranslationError.appleUnsupportedPair(source: names.source, target: names.target)
        }
        if Translation.TranslationError.unableToIdentifyLanguage ~= error {
            return TranslationError.appleCannotIdentifyLanguage
        }
        if Translation.TranslationError.nothingToTranslate ~= error { return TranslationError.emptyResponse }
        if Translation.TranslationError.alreadyCancelled ~= error { return CancellationError() }
        return TranslationError.appleTranslation(error.localizedDescription)
    }
}

/// The real framework. Uses `TranslationSession(installedSource:target:)`, which
/// works without a view and never presents the download sheet.
public struct SystemAppleTranslationEngine: AppleTranslationEngine {
    public init() {}

    public func status(from source: Locale.Language, to target: Locale.Language) async -> AppleLanguageStatus {
        switch await LanguageAvailability().status(from: source, to: target) {
        case .installed: return .installed
        case .supported: return .needsDownload
        case .unsupported: return .unsupported
        @unknown default: return .unsupported
        }
    }

    public func translate(_ text: String, from source: Locale.Language, to target: Locale.Language) async throws -> String {
        let session = TranslationSession(installedSource: source, target: target)
        return try await withTaskCancellationHandler {
            try await session.translate(text).targetText
        } onCancel: {
            session.cancel()
        }
    }
}

/// Is the pair of languages a user translates between ready for Apple
/// Translation? Settings and onboarding show this and offer the download.
public enum AppleTranslationReadiness: Equatable, Sendable {
    case ready
    /// Language names (UI language) whose packs the system still has to download.
    case needsDownload
    /// One direction of the pair is not offered; carries a readable pair ("Cantonese ↔ English").
    case unsupported(String)

    public static func check(
        myLanguageCode: String, foreignLanguageCode: String, engine: AppleTranslationEngine = SystemAppleTranslationEngine()
    ) async -> AppleTranslationReadiness {
        if AppleLanguageMapping.isSame(myLanguageCode, foreignLanguageCode) { return .ready }
        let mine = AppleLanguageMapping.language(forCode: myLanguageCode)
        let foreign = AppleLanguageMapping.language(forCode: foreignLanguageCode)
        let forward = await engine.status(from: foreign, to: mine)
        let backward = await engine.status(from: mine, to: foreign)
        if forward == .unsupported || backward == .unsupported {
            let pair = "\(LanguageCatalog.localizedName(for: myLanguageCode)) ↔ \(LanguageCatalog.localizedName(for: foreignLanguageCode))"
            return .unsupported(pair)
        }
        return forward == .installed && backward == .installed ? .ready : .needsDownload
    }
}
