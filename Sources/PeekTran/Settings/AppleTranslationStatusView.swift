import PeekTranCore
import SwiftUI
import Translation

/// The Apple Translation backend's only setup: are the language packs for the
/// user's two languages on this Mac? Shows the answer and, when a pack is
/// missing, a button that lets the system download it — `prepareTranslation()`
/// presents Apple's own download sheet, which needs a session handed out by
/// `.translationTask` on a view inside a window (so this lives in Settings and
/// Onboarding, not in the floating panel). Shared by both.
struct AppleTranslationStatusView: View {
    @ObservedObject var languages: LanguagePreferences
    @ObservedObject private var navigation = SettingsNavigationState.shared

    @State private var readiness: AppleTranslationReadiness?
    @State private var configuration: TranslationSession.Configuration?
    @State private var preparing = false
    @State private var failure: String?

    private var pairKey: String { languages.myLanguageCode + "|" + languages.foreignLanguageCode }
    private var myName: String { LanguageCatalog.localizedName(for: languages.myLanguageCode) }
    private var foreignName: String { LanguageCatalog.localizedName(for: languages.foreignLanguageCode) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                statusLabel
                Spacer()
                if readiness == .needsDownload || preparing {
                    Button("Download Language Packs…", action: startDownload)
                        .disabled(preparing)
                }
            }
            if let failure {
                Text(failure).font(.caption).foregroundStyle(.red)
            }
        }
        .task(id: pairKey) { await refresh() }
        .task(id: navigation.pendingLanguagePackDownload) { await startRequestedDownload() }
        .translationTask(configuration) { session in
            do {
                try await session.prepareTranslation()
            } catch {
                // Closing the system sheet without downloading also lands here.
                failure = String(localized: "The language packs were not downloaded: \(error.localizedDescription)")
            }
            preparing = false
            await refresh()
        }
    }

    @ViewBuilder private var statusLabel: some View {
        switch readiness {
        case .none:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Checking language packs…")
            }
        case .ready:
            Label {
                Text("Language packs for \(myName) ↔ \(foreignName) are installed")
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
        case .needsDownload:
            Label {
                Text("Language packs for \(myName) ↔ \(foreignName) need to be downloaded")
            } icon: {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(.orange)
            }
        case .unsupported(let pair):
            Label {
                Text("Apple Translation doesn't support \(pair). Change your languages in Settings → General, or use another backend.")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }
    }

    private func refresh() async {
        let mine = languages.myLanguageCode, foreign = languages.foreignLanguageCode
        let result = await AppleTranslationReadiness.check(myLanguageCode: mine, foreignLanguageCode: foreign)
        // The user may have changed a language while the check ran.
        guard mine == languages.myLanguageCode, foreign == languages.foreignLanguageCode else { return }
        readiness = result
    }

    /// The user clicked "Download Language Packs…" next to an error: open the system's download
    /// sheet for the direction that error was about (not necessarily the pair set in Settings).
    private func startRequestedDownload() async {
        guard let request = navigation.pendingLanguagePackDownload else { return }
        navigation.pendingLanguagePackDownload = nil
        let target = request.target
        let source = request.source ?? languages.foreignLanguageCode
        guard await AppleTranslationReadiness.check(myLanguageCode: target, foreignLanguageCode: source) == .needsDownload else { return }
        guard !preparing else { return }
        startDownload(source: AppleLanguageMapping.language(forCode: source), target: AppleLanguageMapping.language(forCode: target))
    }

    private func startDownload() {
        // One language pack serves both directions, so the pair in one direction is enough.
        startDownload(source: AppleLanguageMapping.language(forCode: languages.foreignLanguageCode),
                      target: AppleLanguageMapping.language(forCode: languages.myLanguageCode))
    }

    private func startDownload(source: Locale.Language, target: Locale.Language) {
        failure = nil
        preparing = true
        if let current = configuration, current.source == source, current.target == target {
            configuration?.invalidate()
        } else {
            configuration = TranslationSession.Configuration(source: source, target: target)
        }
    }
}
