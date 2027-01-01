import AppKit
import Combine
import PeekTranCore
import UniformTypeIdentifiers

/// Document translation as the app shell sees it: picks the file, asks before
/// a document goes to a cloud service, owns the one job in the window and tells
/// the app to show it. A file only loads the job (the window shows the direction
/// and waits); translating starts with `startTranslation()`, and saving is its own step.
@MainActor
final class DocumentTranslationController: ObservableObject {
    @Published private(set) var job: DocumentTranslationJob?
    /// Why the last file could not be loaded (shown in the window).
    @Published private(set) var errorMessage: String?
    @Published private(set) var destination: DocumentDestination = .onDevice
    @Published private(set) var backendName = ""
    /// The file being read in the background (nil when none): its name, for the loading notice.
    @Published private(set) var loadingName: String?

    /// Translations kept on disk that were never fully saved (the list in the empty window).
    @Published private(set) var unsaved: [DocumentJobStore.SavedProgress] = []

    var onShowWindow: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onDownloadLanguagePack: ((String?, String) -> Void)?

    private let backend: TranslationBackendConfiguration
    private let languages: LanguagePreferences
    private let interactiveTranslation: SelectionTranslator
    private var jobObserver: AnyCancellable?
    private var loadTask: Task<Void, Never>?

    init(backend: TranslationBackendConfiguration, languages: LanguagePreferences, interactiveTranslation: SelectionTranslator) {
        self.backend = backend
        self.languages = languages
        self.interactiveTranslation = interactiveTranslation
    }

    var isBusy: Bool { job?.isRunning ?? false }
    var isLoading: Bool { loadingName != nil }

    /// "Translate Document…": the window, waiting for a file.
    func showWindow() {
        refreshUnsaved()
        onShowWindow?()
    }

    // MARK: - Unsaved translations

    func refreshUnsaved() {
        Task.detached(priority: .userInitiated) {
            let list = DocumentJobStore.listSavedProgress()
            await MainActor.run { [weak self] in self?.unsaved = list }
        }
    }

    /// The recovery needs the same backend: another backend's translations are another saved progress.
    func canRecover(_ item: DocumentJobStore.SavedProgress) -> Bool {
        item.canRecover && item.backendIdentity == backend.documentBackendIdentity
    }

    /// Opens the original again in the direction it was translated in; the saved paragraphs are picked up
    /// and the translation is ready to save without translating again.
    func recover(_ item: DocumentJobStore.SavedProgress) {
        guard canRecover(item), let url = item.sourceURL else { return }
        begin(url, targetCode: item.targetCode)
    }

    func discardUnsaved(_ item: DocumentJobStore.SavedProgress) {
        DocumentJobStore.discard(item)
        unsaved.removeAll { $0.id == item.id }
    }

    /// Asked when the app quits: a translation that is running or not saved would be left behind. Its progress
    /// stays on disk either way (7 days) and is listed in the Translate Document window.
    func confirmQuit() -> Bool {
        guard let job, job.isRunning || job.hasUnsavedTranslation else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = job.isRunning
            ? String(localized: "Stop translating and quit?")
            : String(localized: "Quit without saving the translation?")
        alert.informativeText = String(localized: "“\(job.sourceURL.lastPathComponent)” has a translation that is not saved. It is kept on this Mac for 7 days; open Translate Document… after restarting and choose it under Unsaved Translations to save it.")
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: String(localized: "Quit"))
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }

    func downloadLanguagePack(source: String?, target: String) { onDownloadLanguagePack?(source, target) }

    /// "Choose File…": a file chooser, then `begin`.
    func chooseDocument() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Translate Document")
        panel.message = String(localized: "Choose a .txt, .md, .docx, .pdf or .epub file to translate")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = DocumentFormat.supportedExtensions.compactMap { UTType(filenameExtension: $0) }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        begin(url)
    }

    /// Loads `url` (chosen, dropped, or opened with PeekTran) and waits for "Start Translation".
    func begin(_ url: URL, targetCode: String? = nil) {
        errorMessage = nil
        onShowWindow?()
        if isBusy {
            errorMessage = String(localized: "Another document is still being translated. Stop it first, or wait for it to finish.")
            return
        }
        guard backend.isConfigured else {
            errorMessage = String(localized: "No translation backend is set up yet. Configure one in Settings → Translation Backend.")
            return
        }
        if let job, job.hasUnsavedTranslation, !confirmLeaving(job, replacing: true) { return }
        let translator = interactiveTranslation
        let busy: @MainActor @Sendable () -> Bool = { translator.isBusy }
        let yield: @Sendable () async -> Void = {
            // A translation the user asked for with a shortcut goes first.
            while await busy() { try? await Task.sleep(nanoseconds: 300_000_000) }
        }
        // Reading and parsing (a PDF of hundreds of pages takes a while) happens in the background; the window
        // shows a loading notice. Choosing another file meanwhile replaces this load.
        loadTask?.cancel()
        loadingName = url.lastPathComponent
        let provider = backend.makeProvider()
        let last = UserDefaults.standard.string(forKey: DocumentLanguages.lastTargetKey)
        let identity = backend.documentBackendIdentity
        let concurrency = backend.documentMaxConcurrency
        let languages = self.languages
        let token = UUID()
        loadToken = token
        loadTask = Task { [weak self] in
            let result: Result<DocumentTranslationJob, Error>
            do {
                result = .success(try await DocumentTranslationJob.load(
                    sourceURL: url, provider: provider, languages: languages, targetOverrideCode: targetCode, lastTargetCode: last,
                    backendIdentity: identity, maxConcurrency: concurrency, beforeEach: yield))
            } catch {
                result = .failure(error)
            }
            guard let self, self.loadToken == token else { return }  // cancelled or replaced: drop it silently
            self.loadTask = nil
            self.loadingName = nil
            switch result {
            case .success(let loaded):
                self.job?.finish()
                self.refreshUnsaved()
                self.destination = self.backend.documentDestination
                self.backendName = self.backend.summary
                self.job = loaded
                self.jobObserver = loaded.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
            case .failure(let error):
                if error is CancellationError { return }
                self.errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private var loadToken: UUID?

    /// "Cancel" while a file is loading: the background read stops and nothing is loaded.
    func cancelLoading() {
        loadToken = nil
        loadTask?.cancel()
        loadTask = nil
        loadingName = nil
    }

    /// "Start Translation". Before a whole document goes to a cloud service, asked once per document.
    func startTranslation() {
        guard let job else { return }
        if case .cloud(let host) = destination,
           !confirmSendingToCloud(host: host, name: job.sourceURL.lastPathComponent, characters: job.characterCount) { return }
        UserDefaults.standard.set(job.targetCode, forKey: DocumentLanguages.lastTargetKey)
        job.start()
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
        refreshUnsaved()
    }

    func retryOrContinue() { job?.start() }

    /// "Choose Another File…" from a loaded document.
    func chooseAnother() { chooseDocument() }

    // MARK: - Leaving

    /// Whether the window may close. A translation that is running or not saved asks first.
    func confirmClose() -> Bool {
        // A file still loading has nothing to lose: closing cancels it.
        guard let job, job.isRunning || job.hasUnsavedTranslation else { return true }
        return confirmLeaving(job, replacing: false)
    }

    /// The window closed: a running translation stops, its progress stays.
    func windowClosed() {
        cancelLoading()
        job?.finish()
        job = nil
        errorMessage = nil
        refreshUnsaved()
    }

    private func confirmLeaving(_ job: DocumentTranslationJob, replacing: Bool) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = job.isRunning
            ? String(localized: "Stop translating and close?")
            : String(localized: "Leave without saving the translation?")
        alert.informativeText = String(localized: "What is translated is kept on this Mac for 7 days. Put the same file in this window again to continue or to save it without translating again.")
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: replacing ? String(localized: "Choose Another File") : String(localized: "Close"))
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }

    // MARK: - Saving

    /// "Save Translation" / "Save Bilingual Version": beside the original; a save panel when that folder does not take it.
    func save(_ kind: DocumentOutput.Kind) {
        guard let job else { return }
        do {
            try job.save(kind)
        } catch DocumentError.cannotWrite {
            saveAs(kind)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func saveAs(_ kind: DocumentOutput.Kind) {
        guard let job else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = DocumentOutput.candidateURL(for: job.sourceURL, targetCode: job.targetCode, number: 1, kind: kind, fileExtension: job.format.outputExtension).lastPathComponent
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try job.export(kind, to: url)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    func open(_ url: URL) { NSWorkspace.shared.open(url) }
}
