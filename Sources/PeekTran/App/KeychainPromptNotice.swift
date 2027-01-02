import AppKit
import QuartzCore

/// Said before macOS asks for the login password, so the system dialog is not a surprise.
enum KeychainPromptNotice {
    /// False means "Not Now": the system is not asked.
    static func confirm() -> Bool {
        guard Thread.isMainThread else { return true }
        return MainActor.assumeIsolated {
            let alert = NSAlert()
            alert.messageText = String(localized: "macOS will ask for your login password")
            alert.informativeText = String(localized: "After an update, macOS asks once for your login password so PeekTran can use the API Key you saved. In that dialog, click “Always Allow”.")
            alert.addButton(withTitle: String(localized: "Continue"))
            alert.addButton(withTitle: String(localized: "Not Now"))
            alert.window.animationBehavior = .none
            let proceed = runInFront(alert) == .alertFirstButtonReturn
            if proceed { lowerFloatingWindowsUntilNextTurn() }
            CATransaction.flush()
            return proceed
        }
    }

    /// Runs `alert` above the translation panel, even when macOS does not let
    /// PeekTran become the active app, and hands the keyboard back afterwards.
    @MainActor
    static func runInFront(_ alert: NSAlert) -> NSApplication.ModalResponse {
        let previousKeyWindow = NSApp.keyWindow
        NSApp.activate(ignoringOtherApps: true)
        let window = alert.window
        let raise: @MainActor @Sendable () -> Void = {
            window.level = .modalPanel
            window.orderFrontRegardless()
        }
        // Again once the modal session is up, and whenever the app's active
        // state changes under it: the notice was seen at the normal level,
        // behind the floating panel.
        RunLoop.main.perform(inModes: [.modalPanel]) { MainActor.assumeIsolated(raise) }
        let observers = [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated(raise)
            }
        }
        let response = alert.runModal()
        observers.forEach(NotificationCenter.default.removeObserver)
        // The Keychain read that follows blocks this thread until the user
        // answers macOS: take the notice off screen now, or it stays behind
        // the system dialog with a spinning cursor.
        window.orderOut(nil)
        if let previousKeyWindow, previousKeyWindow.isVisible { previousKeyWindow.makeKey() }
        return response
    }

    /// Keeps the translation panel from covering macOS's password dialog. The
    /// read that shows it blocks the main thread, so the levels come back only
    /// once the user has answered.
    @MainActor
    static func lowerFloatingWindowsUntilNextTurn() {
        let floating = NSApp.windows.filter { $0.isVisible && $0.level == .floating }
        floating.forEach { $0.level = .normal }
        DispatchQueue.main.async {
            floating.forEach { $0.level = .floating }
        }
    }
}
