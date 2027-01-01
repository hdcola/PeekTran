import AppKit
import Combine
import PeekTranCore
import OSLog
import SwiftUI

/// Owns the selection translation feature's app-side pieces — the panel,
/// its global hot keys, and the ⌥A/⌥S flows that feed `SelectionTranslator`
/// — the same split `AppDelegate`/`RecordingSession` use: engine state and
/// logic in Core, AppKit glue here. Constructed once by `AppDelegate` at
/// launch, so the hot keys work before any menu/window is ever opened.
@MainActor
final class SelectionTranslationController: ObservableObject {
    /// Something the panel should tell the user about how the text got
    /// there (or didn't), shown above the result.
    enum Notice: Equatable {
        /// ⌥A couldn't read the selection — no Accessibility permission.
        case accessibilityNeeded
        /// ⌥S can't freeze the screen — no Screen Recording permission.
        case screenRecordingNeeded
        case nothingRecognized
        case captureFailed
        /// Text recognition is running (the first run after install can take a while).
        case recognizing
        /// Vision itself failed, not just "no text in the box".
        case recognitionFailed
        /// No installed system voice speaks this language (display name).
        case voiceUnavailable(String)
        /// The source text is too short or too mixed to tell its language,
        /// so there is no voice to pick.
        case speechLanguageUnknown
    }

    let translator: SelectionTranslator
    let speaker = SelectionSpeaker()
    @Published private(set) var notice: Notice?
    /// Bumped whenever the source pane should take focus and select all —
    /// see `PanelTextView.focusRequest`.
    @Published private(set) var sourceFocusRequest = 0
    @Published private(set) var shortcuts: [GlobalShortcutAction: GlobalShortcut] = [:]
    /// While Settings is recording a new combination every hot key is
    /// released, so pressing the current one records it instead of
    /// summoning the panel.
    @Published var isRecordingShortcut = false {
        didSet { hotKeys.values.forEach { $0.setSuspended(isRecordingShortcut) } }
    }

    /// Whether pressing ⌘C twice in quick succession translates the copied
    /// text. Until the user has chosen, it follows the permission: on once
    /// Input Monitoring is granted (granting it can only mean they want it),
    /// otherwise off, because enabling it asks for that permission.
    @Published var isDoubleCopyEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isDoubleCopyEnabled, forKey: Self.doubleCopyDefaultsKey)
            // Only the user switching it on asks for the permission: launch
            // never shows the "receive keystrokes from any application"
            // prompt out of the blue.
            if isDoubleCopyEnabled, !DoubleCopyMonitor.isGranted { DoubleCopyMonitor.requestPermission() }
            updateDoubleCopyMonitor()
        }
    }

    static let doubleCopyDefaultsKey = "org.hdcola.peektran.doubleCopyEnabled"
    private static var storedDoubleCopyChoice: Bool? { UserDefaults.standard.object(forKey: doubleCopyDefaultsKey) as? Bool }

    private let panel = SelectionTranslationPanel()
    private var doubleCopyMonitor: DoubleCopyMonitor?
    private var hotKeys: [GlobalShortcutAction: GlobalHotKey] = [:]
    private var isReadingSelection = false
    private var isCapturing = false
    private var resignKeyObserver: NSObjectProtocol?
    private var becomeKeyObserver: NSObjectProtocol?
    private var panelShownAt = Date.distantPast
    private var panelHasBeenKey = false
    private static let log = Logger(subsystem: "org.hdcola.peektran", category: "capture")
    private var speechCancellables: Set<AnyCancellable> = []

    /// Describes the active backend ("Custom API · gpt-4o-mini") for the panel header.
    private let backendName: () -> String
    /// Opens Settings on the translation backend tab; set by `AppDelegate`.
    var onOpenSettings: (() -> Void)?
    var onDownloadLanguagePack: ((String?, String) -> Void)?
    /// A shortcut was pressed: a chance to start loading the local model early.
    var onWillTranslate: (() -> Void)?

    init(translator: SelectionTranslator, backendName: @escaping () -> String) {
        self.translator = translator
        self.backendName = backendName
        let hasInputMonitoring = DoubleCopyMonitor.hasPermission
        isDoubleCopyEnabled = DoubleCopyPreference.isEnabled(stored: Self.storedDoubleCopyChoice, hasPermission: hasInputMonitoring)
        Self.log.info("double ⌘C: stored=\(String(describing: Self.storedDoubleCopyChoice), privacy: .public) inputMonitoring=\(hasInputMonitoring, privacy: .public) enabled=\(self.isDoubleCopyEnabled, privacy: .public)")
        panel.contentView = NSHostingView(rootView: SelectionTranslationView(controller: self, translator: translator, speaker: speaker))
        panel.positionOnActiveScreen()
        panel.onHide = { [weak self] in self?.speaker.stop() }
        becomeKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.panelHasBeenKey = true }
        }
        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.hideIfFocusLeft() }
        }

        // A new translation starting silences whatever is being read; one
        // finishing is read aloud when the user asked for that.
        translator.$phase
            .sink { [weak self] phase in
                if phase == .translating { self?.speaker.stop() }
            }
            .store(in: &speechCancellables)
        translator.$finishedTranslationCount
            .dropFirst()
            .sink { [weak self] _ in
                guard let self, speaker.autoSpeakResult, panel.isVisible else { return }
                speak(.result)
            }
            .store(in: &speechCancellables)

        for action in GlobalShortcutAction.allCases {
            let shortcut = Self.storedShortcut(for: action)
            let hotKey = GlobalHotKey(shortcut: shortcut) { [weak self] in self?.perform(action) }
            hotKeys[action] = hotKey
            // A stored/default combination the system refused (another app
            // holds it) reads as unset rather than claiming a hot key that
            // does nothing.
            if let registered = hotKey?.shortcut { shortcuts[action] = registered }
        }

        doubleCopyMonitor = DoubleCopyMonitor { [weak self] in self?.translateCopiedText() }
        updateDoubleCopyMonitor()

        // The listener (`CopyKeyEventTap`) retries until Input Monitoring is
        // granted, and is restarted on every change of the permission anyway
        // (checked whenever the app comes forward, which is what happens after
        // the user flips the switch in System Settings, and by the shared
        // permission monitor's poll).
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // Coming back from System Settings: try the key listener
                // again right away instead of at its next tick.
                self?.doubleCopyMonitor?.retryInstall()
                PermissionMonitor.shared.refresh()
            }
        }
        PermissionMonitor.shared.$hasInputMonitoring
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] granted in self?.inputMonitoringChanged(granted: granted) }
            .store(in: &speechCancellables)
        PermissionMonitor.shared.refresh()
        // The system can answer "not granted" for a moment right after launch
        // (before its permission service has caught up); look again.
        Task { @MainActor in
            for delay in [1, 3, 8] {
                try? await Task.sleep(for: .seconds(delay))
                PermissionMonitor.shared.refresh()
            }
        }
    }

    deinit {
        // Block-based observers aren't removed automatically. The
        // controller lives as long as the app today; this keeps it honest
        // if that ever changes.
        if let resignKeyObserver {
            NotificationCenter.default.removeObserver(resignKeyObserver)
        }
        if let becomeKeyObserver {
            NotificationCenter.default.removeObserver(becomeKeyObserver)
        }
    }

    var isPanelVisible: Bool { panel.isVisible }
    var currentBackendName: String { backendName() }

    func openSettings() { onOpenSettings?() }
    func downloadLanguagePack(source: String?, target: String) { onDownloadLanguagePack?(source, target) }

    // MARK: - Shortcuts

    func perform(_ action: GlobalShortcutAction) {
        onWillTranslate?()
        switch action {
        case .translateSelection: toggleWithSelection()
        case .captureText: captureAndTranslate()
        }
    }

    /// Returns an error message when `shortcut` can't be used for `action`.
    func setShortcut(_ shortcut: GlobalShortcut?, for action: GlobalShortcutAction) -> String? {
        if let shortcut, let other = shortcuts.first(where: { $0.key != action && $0.value == shortcut })?.key {
            return String(localized: "\(shortcut.displayText) is already used for “\(other.title)”")
        }
        guard let hotKey = hotKeys[action] else { return String(localized: "Unable to register the global shortcut") }
        guard hotKey.update(to: shortcut) else {
            return String(localized: "\(shortcut?.displayText ?? "") is already taken by the system or another app")
        }
        shortcuts[action] = shortcut
        let defaults = UserDefaults.standard
        if shortcut == action.defaultShortcut {
            defaults.removeObject(forKey: action.defaultsKey)
        } else {
            // Empty data means "deliberately unset" — distinct from a
            // missing key, which means "use the default".
            defaults.set(shortcut.flatMap { try? JSONEncoder().encode($0) } ?? Data(), forKey: action.defaultsKey)
        }
        return nil
    }

    private static func storedShortcut(for action: GlobalShortcutAction) -> GlobalShortcut? {
        guard let data = UserDefaults.standard.data(forKey: action.defaultsKey) else { return action.defaultShortcut }
        return try? JSONDecoder().decode(GlobalShortcut.self, from: data)
    }

    // MARK: - Panel

    /// The menu bar's entry point: shows the panel as it was left, without
    /// reading any selection.
    func showPanel() {
        guard !panel.isVisible else { return }
        panel.positionOnActiveScreen()
        panelShownAt = Date()
        panelHasBeenKey = false
        panel.makeKeyAndOrderFront(nil)
        sourceFocusRequest += 1
    }

    func resetPanelPosition() {
        panel.resetRememberedPosition()
    }

    func hidePanel() {
        panel.orderOut(nil)
    }

    /// Clicking back into another app hides the panel, like Cida's — but not
    /// while it is still settling in, and not while it shows something the
    /// user needs to read (see `PanelFocusPolicy`).
    private func hideIfFocusLeft() {
        // Re-checked on the next turn of the run loop, once key status settles.
        DispatchQueue.main.async { [weak self] in
            guard let self, panel.isVisible else { return }
            let failed: Bool
            if case .failed = translator.phase { failed = true } else { failed = false }
            let policy = PanelFocusPolicy(
                shownAt: panelShownAt, hasBeenKey: panelHasBeenKey, isKey: panel.isKeyWindow,
                hasPendingNotice: notice != nil, isBusyOrFailed: translator.isBusy || failed
            )
            if policy.shouldHide() { hidePanel() }
        }
    }

    /// ⌥A: hides a visible panel; otherwise reads the frontmost app's
    /// selection first, so a new one appears in the panel already being
    /// translated. The translation keeps running while the panel is hidden,
    /// and an unchanged selection keeps its result (`SelectionTranslator.load(_:)`).
    private func toggleWithSelection() {
        guard !isCapturing else { return }
        if panel.isVisible {
            hidePanel()
            return
        }
        guard !isReadingSelection else { return }
        isReadingSelection = true
        Task { @MainActor in
            let trusted = SelectedTextReader.isAccessibilityTrusted
            let selection = trusted ? await SelectedTextReader.read() : nil
            isReadingSelection = false
            notice = trusted ? nil : .accessibilityNeeded
            if let selection { translator.load(selection) }
            showPanel()
        }
    }

    private func inputMonitoringChanged(granted: Bool) {
        Self.log.info("input monitoring changed: granted=\(granted, privacy: .public)")
        if DoubleCopyPreference.shouldEnable(stored: Self.storedDoubleCopyChoice, permissionGranted: granted) {
            isDoubleCopyEnabled = true
        }
        // A listener that is already hearing keys is left alone (restarting
        // it would make the state flip back and forth).
        if InputMonitoringStatus.needsListenerRestart(listenerActive: DoubleCopyMonitor.isListening) {
            doubleCopyMonitor?.stop()
        }
        updateDoubleCopyMonitor()
        doubleCopyMonitor?.retryInstall()
    }

    private func updateDoubleCopyMonitor() {
        if isDoubleCopyEnabled {
            doubleCopyMonitor?.start()
        } else {
            doubleCopyMonitor?.stop()
        }
    }

    /// ⌘C ⌘C: the application has just copied the selection, so the text is
    /// on the pasteboard — read it, leave the pasteboard alone (the user
    /// asked for that copy), and show the panel translating it.
    private func translateCopiedText() {
        onWillTranslate?()
        Self.log.notice("double ⌘C heard (busy=\(self.isCapturing || self.isReadingSelection, privacy: .public))")
        guard !isCapturing, !isReadingSelection else { return }
        isReadingSelection = true
        Task { @MainActor in
            defer { isReadingSelection = false }
            try? await Task.sleep(for: DoubleCopyMonitor.copySettleDelay)
            let text = PasteboardSelectionCopier.copiedText(on: .general)
            guard let text else { return }
            notice = nil
            translator.load(text)
            // Unlike ⌥A this never toggles: a panel that is already up (maybe
            // half behind another window) comes to the front with the new text.
            if panel.isVisible {
                panel.moveToActiveScreenIfElsewhere()
                panel.makeKeyAndOrderFront(nil)
                sourceFocusRequest += 1
            } else {
                showPanel()
            }
        }
    }

    /// ⌥S: freezes the screen under the pointer, lets the user frame some
    /// text, recognizes it on-device, and shows the panel translating it.
    private func captureAndTranslate() {
        guard !isCapturing, !isReadingSelection else { return }
        hidePanel()
        guard ScreenFreezer.hasPermission else {
            ScreenFreezer.requestPermission()
            notice = .screenRecordingNeeded
            showPanel()
            return
        }
        isCapturing = true
        Task { @MainActor in
            defer { isCapturing = false }
            let mouse = NSEvent.mouseLocation
            guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else {
                return
            }
            let frozen: CGImage
            do {
                frozen = try await ScreenFreezer.capture(screen)
            } catch {
                notice = .captureFailed
                showPanel()
                return
            }
            guard let region = await CaptureOverlay.selectRegion(of: frozen, on: screen) else { return }
            // Recognition can take a while the first time (Vision compiles its
            // model); show the panel now so the user sees something is happening.
            notice = .recognizing
            showPanel()
            do {
                let recognized = try await ScreenTextRecognizer.recognizeContent(
                    in: region, languageCodes: [translator.myLanguageCode, translator.foreignLanguageCode]
                )
                switch recognized {
                case .text(let text):
                    notice = nil
                    translator.load(text)
                case .table(let grid):
                    notice = nil
                    translator.load(table: grid)
                case nil:
                    notice = .nothingRecognized
                }
            } catch {
                Self.log.error("Text recognition failed: \(String(describing: error), privacy: .public)")
                notice = .recognitionFailed
            }
            showPanel()
        }
    }

    // MARK: - Speech

    /// Reads (or, if it is already being read, stops reading) one pane. The
    /// source's language is detected from what is in the pane right now,
    /// not from the last translation — the user may have edited it since.
    func speak(_ target: SelectionSpeaker.Target) {
        // A press while this pane is being read is always "stop" — whatever
        // the pane holds by now (it may have been emptied mid-reading).
        if speaker.speaking == target {
            speaker.stop()
            return
        }
        let text: String
        let languageCode: String?
        switch target {
        case .source:
            text = translator.sourceText
            languageCode = SelectionLanguageDirection.detectLanguageCode(
                of: text, myLanguageCode: translator.myLanguageCode, foreignLanguageCode: translator.foreignLanguageCode
            )
        case .result:
            text = translator.resultText
            languageCode = translator.targetCode
        }
        guard let languageCode else {
            notice = .speechLanguageUnknown
            return
        }
        if speaker.toggle(target, text: text, languageCode: languageCode) {
            switch notice {
            case .voiceUnavailable, .speechLanguageUnknown: notice = nil
            default: break
            }
        } else if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            notice = .voiceUnavailable(LanguageCatalog.localizedName(for: languageCode))
        }
    }

    func openSpokenContentSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?SpokenContent") else { return }
        NSWorkspace.shared.open(url)
    }

    func dismissNotice() {
        notice = nil
    }

    func openAccessibilitySettings() {
        SelectedTextReader.requestAccessibilityPermission()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    func openInputMonitoringSettings() {
        DoubleCopyMonitor.requestPermission()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
    }

    func openScreenRecordingSettings() {
        // Asking first is what puts the app into the list in System Settings
        // (a closed-over no-op once granted or already asked this launch).
        ScreenFreezer.requestPermission()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }
}
