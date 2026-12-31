import AppKit
import Combine
import PeekTranCore
import UniformTypeIdentifiers

/// Document translation as the app shell sees it: picks the file, asks before
/// a document goes to a cloud service, owns the one running job and tells the
/// app to show its window.
@MainActor
final class DocumentTranslationController: ObservableObject {
    static let bilingualKey = "org.hdcola.peektran.document.bilingual"

    @Published private(set) var job: DocumentTranslationJob?
    /// Why the last file could not be started (shown in the window).
    @Published private(set) var errorMessage: String?
    @Published private(set) var destination: DocumentDestination = .onDevice
    @Published private(set) var backendName = ""

    var onShowWindow: (() -> Void)?
    var onOpenSettings: (() -> Void)?

    private let backend: TranslationBackendConfiguration
    private let languages: LanguagePreferences
    private let interactiveTranslation: SelectionTranslator
    private var jobObserver: AnyCancellable?

    init(backend: TranslationBackendConfiguration, languages: LanguagePreferences, interactiveTranslation: SelectionTranslator) {
        self.backend = backend
        self.languages = languages
        self.interactiveTranslation = interactiveTranslation
    }

    var isBusy: Bool { job?.isRunning ?? false }

    /// "Translate Document…": a file chooser, then `begin`.
    func chooseDocument() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Translate Document")
        panel.message = String(localized: "Choose a .txt, .md or .docx file to translate")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = DocumentFormat.supportedExtensions.compactMap { UTType(filenameExtension: $0) }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        begin(url)
    }

    /// Starts translating `url` (chosen, dropped, or opened with PeekTran).
    func begin(_ url: URL) {
        errorMessage = nil
        if isBusy {
            errorMessage = String(localized: "Another document is still being translated. Stop it first, or wait for it to finish.")
            onShowWindow?()
            return
        }
        guard backend.isConfigured else {
            job = nil
            errorMessage = String(localized: "No translation backend is set up yet. Configure one in Settings → Translation Backend.")
            onShowWindow?()
            return
        }
        let translator = interactiveTranslation
        let busy: @MainActor @Sendable () -> Bool = { translator.isBusy }
        let yield: @Sendable () async -> Void = {
            // A translation the user asked for with a shortcut goes first.
            while await busy() { try? await Task.sleep(nanoseconds: 300_000_000) }
        }
        let started: DocumentTranslationJob
        do {
            started = try DocumentTranslationJob(
                sourceURL: url, provider: backend.makeProvider(), languages: languages,
                backendIdentity: backend.documentBackendIdentity, maxConcurrency: backend.documentMaxConcurrency,
                bilingual: UserDefaults.standard.bool(forKey: Self.bilingualKey), beforeEach: yield)
        } catch {
            job = nil
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            onShowWindow?()
            return
        }
        destination = backend.documentDestination
        backendName = backend.summary
        job = started
        jobObserver = started.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        onShowWindow?()
        if case .cloud(let host) = destination, !confirmSendingToCloud(host: host, name: url.lastPathComponent, characters: started.characterCount) {
            job = nil
            return
        }
        started.start()
    }

    /// Asked once per document: the whole text goes to the service. "Don't ask
    /// again" is remembered for that service only.
    private func confirmSendingToCloud(host: String, name: String, characters: Int) -> Bool {
        let consent = DocumentCloudConsent()
        guard consent.needsConfirmation(host: host) else { return true }
        let alert = NSAlert()
        alert.messageText = String(localized: "Send this document to \(host)?")
        alert.informativeText = String(localized: "The text of “\(name)” (about \(characters) characters) is sent to \(host) to be translated. Translating with the local model or Apple Translation keeps it on this Mac.")
        alert.addButton(withTitle: String(localized: "Translate"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = String(localized: "Don't ask again for \(host)")
        NSApp.activate(ignoringOtherApps: true)
        let accepted = alert.runModal() == .alertFirstButtonReturn
        if accepted, alert.suppressionButton?.state == .on { consent.stopAsking(host: host) }
        return accepted
    }

    func stop() { job?.cancel(keepProgress: true) }

    func discardProgress() {
        job?.cancel(keepProgress: false)
        job = nil
    }

    func retryOrContinue() { job?.start() }

    /// Closing the window ends a running translation (its progress stays on disk).
    func windowClosed() { job?.cancel(keepProgress: true) }

    func saveAs() {
        guard let job else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = DocumentOutput.candidateURL(for: job.sourceURL, targetCode: job.targetCode, number: 1).lastPathComponent
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try job.export(to: url)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// "Save What Is Translated" on a stopped run.
    func savePartial() {
        guard let job else { return }
        do {
            try job.savePartial()
        } catch {
            saveAs()
        }
    }

    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    func open(_ url: URL) { NSWorkspace.shared.open(url) }
}
