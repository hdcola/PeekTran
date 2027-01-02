import AppKit
import Combine
import PeekTranCore
import SwiftUI

/// Owns the translation controller (constructed eagerly, in `init()`, not
/// lazily from some SwiftUI view's `onAppear`): `MenuBarExtra` only
/// instantiates its content the first time the user opens it, but the global
/// hot keys must work from launch.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, ObservableObject {
    static let onboardingCompletedKey = "org.hdcola.peektran.hasCompletedOnboarding"

    let backend: TranslationBackendConfiguration
    let selectionController: SelectionTranslationController
    let documentController: DocumentTranslationController
    /// "Compare Two PDFs": two files from disk in the side-by-side window.
    let fileCompare: FileCompareController
    /// Shares this Mac's local model with other devices (off until turned on in Settings).
    let shareNode: ShareNode
    /// Pairing this Mac with someone else's node; lives as long as the app so Settings can come and go.
    let pairing: NodePairingController

    /// Kept alive only for as long as the window itself is open.
    private var onboardingWindow: NSWindow?
    private var whatsNewWindow: NSWindow?
    private var documentWindow: NSWindow?
    private var compareWindow: NSWindow?
    private var fileChooserWindow: NSWindow?
    /// Its own window: closing the document window closes `compareWindow`, which belongs to that run.
    private var fileCompareWindow: NSWindow?
    private let whatsNewStore = WhatsNewStore()
    /// Which wizard/Settings windows are open: while any is, the app shows a
    /// Dock icon so the user can find its way back to them.
    private var dockPresence = DockPresenceTracker()
    /// The policy to restore when the last such window closes (`.accessory`
    /// for the `LSUIElement` menu-bar app).
    private var policyBeforeDock: NSApplication.ActivationPolicy = .accessory
    private var pairingObserver: AnyCancellable?
    private var dockObservers: [ObjectIdentifier: [NSObjectProtocol]] = [:]

    override init() {
        let credentials = KeychainAPICredentialStore(confirmPrompt: { KeychainPromptNotice.confirm() })
        let configuration = TranslationBackendConfiguration(customAPI: CustomAPIConfiguration(credentials: credentials))
        backend = configuration
        shareNode = ShareNode(handler: configuration.makeShareHandler(), streamHandler: configuration.makeShareStreamHandler())
        pairing = NodePairingController(configuration: configuration.customAPI)
        selectionController = SelectionTranslationController(
            translator: SelectionTranslator(provider: configuration.makeProvider()),
            backendName: { [configuration] in configuration.summary }
        )
        documentController = DocumentTranslationController(
            backend: configuration, languages: selectionController.translator.languages,
            interactiveTranslation: selectionController.translator)
        fileCompare = FileCompareController(languages: selectionController.translator.languages)
        super.init()
        documentController.onShowWindow = { [weak self] in self?.showDocumentWindow() }
        documentController.onShowCompare = { [weak self] model in self?.showCompareWindow(model) }
        documentController.onCloseCompare = { [weak self] in self?.compareWindow?.close() }
        documentController.onCompareFiles = { [weak self] in self?.showFileChooser() }
        fileCompare.onShow = { [weak self] model in self?.showFileCompareWindow(model) }
        selectionController.onOpenSettings = { [weak self] in self?.openSettings(tab: .translation) }
        selectionController.onDownloadLanguagePack = { [weak self] source, target in self?.openLanguagePackDownload(source: source, target: target) }
        documentController.onOpenSettings = { [weak self] in self?.openSettings(tab: .translation) }
        documentController.onDownloadLanguagePack = { [weak self] source, target in self?.openLanguagePackDownload(source: source, target: target) }
        selectionController.onWillTranslate = { [weak self] in self?.preloadLocalModel() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Pin which UI language this launch resolved, before Settings can
        // change the stored override (see `AppLanguage`).
        _ = AppLanguage.runningCode
        // Pay Vision's first-use model compile (and repair a half-written
        // cache) now rather than during the user's first ⌥S.
        ScreenTextRecognizer.warmUp()
        shareNode.startIfEnabled()
        // Saved document-translation progress is kept for seven days.
        Task.detached(priority: .utility) { DocumentJobStore.purgeExpired() }
        // Load the local model shortly after launch, off the main thread, so the
        // first translation does not pay for it and launch is not slowed.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            self?.preloadLocalModel()
        }
        // A device asking to pair needs an answer: show Model Sharing, where the code is.
        pairingObserver = shareNode.$pairingRequests
            .map(\.count)
            .scan((0, 0)) { ($0.1, $1) }
            .sink { [weak self] previous, count in
                if count > previous { self?.openSettings(tab: .sharing) }
            }
        let completedOnboarding = UserDefaults.standard.bool(forKey: Self.onboardingCompletedKey)
        // A first install is marked up to date (onboarding covers everything);
        // after an update the unseen notes show once.
        let whatsNew = whatsNewStore.entriesAtLaunch(hasCompletedOnboarding: completedOnboarding)
        if !completedOnboarding {
            showOnboarding()
        } else if !whatsNew.isEmpty {
            showWhatsNew(whatsNew)
        }
    }

    // MARK: - What's New

    /// Settings › About › "See What's New": every note, whatever was seen.
    func showAllWhatsNew() {
        showWhatsNew(WhatsNewCatalog.allEntriesNewestFirst)
    }

    private func showWhatsNew(_ entries: [WhatsNewEntry]) {
        if let whatsNewWindow {
            NSApp.activate(ignoringOtherApps: true)
            if whatsNewWindow.isMiniaturized { whatsNewWindow.deminiaturize(nil) }
            whatsNewWindow.makeKeyAndOrderFront(nil)
            return
        }
        let hosting = NSHostingController(
            rootView: WhatsNewView(entries: entries, onDismiss: { [weak self] in self?.whatsNewWindow?.close() })
        )
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable]
        window.title = String(localized: "What's New")
        window.isReleasedWhenClosed = false
        window.center()
        window.delegate = self
        whatsNewWindow = window
        trackForDock(window, id: "whatsNew")
    }

    // MARK: - Document translation

    /// Finder's "Open With", or a file dropped on the app icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first(where: { DocumentFormat(fileExtension: $0.pathExtension) != nil }) ?? urls.first else { return }
        documentController.begin(url)
    }

    func showCompareWindow(_ model: CompareModel) {
        compareWindow?.close()
        compareWindow = makeCompareWindow(model, id: "compare")
    }

    private func showFileCompareWindow(_ model: CompareModel) {
        fileCompareWindow?.close()
        fileCompareWindow = makeCompareWindow(model, id: "fileCompare")
        fileChooserWindow?.close()
    }

    func showFileChooser() {
        if let fileChooserWindow {
            NSApp.activate(ignoringOtherApps: true)
            if fileChooserWindow.isMiniaturized { fileChooserWindow.deminiaturize(nil) }
            fileChooserWindow.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(contentViewController: NSHostingController(rootView: FileCompareView(controller: fileCompare)))
        window.styleMask = [.titled, .closable]
        window.title = String(localized: "Compare Two PDFs")
        window.isReleasedWhenClosed = false
        window.center()
        window.delegate = self
        fileChooserWindow = window
        trackForDock(window, id: "fileChooser")
    }

    private func makeCompareWindow(_ model: CompareModel, id: String) -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: CompareView(model: model)))
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        window.title = String(localized: "Compare: Original and Translation")
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 1100, height: 780))
        window.center()
        window.delegate = self
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        trackForDock(window, id: id)
        return window
    }

    func showDocumentWindow() {
        if let documentWindow {
            NSApp.activate(ignoringOtherApps: true)
            if documentWindow.isMiniaturized { documentWindow.deminiaturize(nil) }
            documentWindow.makeKeyAndOrderFront(nil)
            return
        }
        let hosting = NSHostingController(rootView: DocumentTranslationView(controller: documentController))
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable]
        window.title = String(localized: "Translate Document")
        window.isReleasedWhenClosed = false
        window.center()
        window.delegate = self
        documentWindow = window
        trackForDock(window, id: "document")
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        documentController.confirmQuit() ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        pairing.cancel()
        shareNode.stop()
        // ggml's Metal backend asserts at exit if the model is still loaded.
        TranslationBackendConfiguration.unloadLocalModel()
    }

    private func preloadLocalModel() {
        backend.preloadLocalModelIfNeeded(sharing: shareNode.isEnabled)
    }

    func openSettings(tab: SettingsTab) {
        hidePanelAndActivate()
        SettingsNavigationState.shared.open(tab)
    }

    /// Settings → Translation Backend, and the system's language pack download sheet right away.
    func openLanguagePackDownload(source: String?, target: String) {
        SettingsNavigationState.shared.pendingLanguagePackDownload = .init(source: source, target: target)
        openSettings(tab: .translation)
    }

    private func hidePanelAndActivate() {
        selectionController.hidePanel()
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Onboarding

    func showOnboarding() {
        if let onboardingWindow {
            NSApp.activate(ignoringOtherApps: true)
            if onboardingWindow.isMiniaturized { onboardingWindow.deminiaturize(nil) }
            onboardingWindow.makeKeyAndOrderFront(nil)
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        let height = min(640, (NSScreen.main?.visibleFrame.height ?? 800) - 120)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: height),
            styleMask: [.titled, .closable],
            backing: .buffered, defer: false
        )
        window.title = String(localized: "Welcome to PeekTran")
        window.isReleasedWhenClosed = false
        window.center()
        window.contentView = NSHostingView(
            rootView: OnboardingView(
                selectionController: selectionController,
                backend: backend,
                onOpenTranslationSettings: { [weak self] in self?.openSettings(tab: .translation) },
                onFinished: { [weak window] in window?.close() }
            )
        )
        onboardingWindow = window
        window.delegate = self
        trackForDock(window, id: "onboarding")
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender === documentWindow ? documentController.confirmClose() : true
    }

    func windowWillClose(_ notification: Notification) {
        let closing = notification.object as? NSWindow
        if closing === onboardingWindow {
            // Any way of closing it counts as done, so it doesn't nag.
            UserDefaults.standard.set(true, forKey: Self.onboardingCompletedKey)
            onboardingWindow = nil
        } else if closing === documentWindow {
            documentController.windowClosed()
            documentWindow = nil
        } else if closing === compareWindow {
            compareWindow = nil
        } else if closing === fileChooserWindow {
            fileCompare.cancel()
            fileChooserWindow = nil
        } else if closing === fileCompareWindow {
            fileCompareWindow = nil
        } else if closing === whatsNewWindow {
            // Any way of closing it counts as seen, so it doesn't nag.
            whatsNewStore.markSeen()
            whatsNewWindow = nil
        }
    }

    // MARK: - Dock presence

    /// Gives the app a Dock icon (`.regular`) while `window` is open and
    /// restores the previous policy once the last tracked window closes.
    /// Safe to call repeatedly for the same window (Settings calls it each
    /// time its view appears).
    func trackForDock(_ window: NSWindow, id: String) {
        let key = ObjectIdentifier(window)
        if dockObservers[key] == nil {
            let center = NotificationCenter.default
            let becameKey = center.addObserver(
                forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.dockWindowOpened(id) }
            }
            let closing = center.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.dockWindowClosed(id)
                    // The wizard is deallocated on close, so drop its
                    // observers; Settings' window persists and re-keys.
                    if id != "settings" { self?.removeDockObservers(for: key) }
                }
            }
            dockObservers[key] = [becameKey, closing]
        }
        dockWindowOpened(id)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func removeDockObservers(for key: ObjectIdentifier) {
        dockObservers.removeValue(forKey: key)?.forEach(NotificationCenter.default.removeObserver)
    }

    private func dockWindowOpened(_ id: String) {
        let before = NSApp.activationPolicy()
        guard dockPresence.windowOpened(id) == .showDock else { return }
        if before != .regular { policyBeforeDock = before }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func dockWindowClosed(_ id: String) {
        guard dockPresence.windowClosed(id) == .hideDock else { return }
        NSApp.setActivationPolicy(policyBeforeDock)
    }
}
