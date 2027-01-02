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
            NSApp.activate(ignoringOtherApps: true)
            alert.window.animationBehavior = .none
            let proceed = alert.runModal() == .alertFirstButtonReturn
            // The Keychain read that follows blocks this thread until the user
            // answers macOS: take the notice off screen now, or it stays behind
            // the system dialog with a spinning cursor.
            alert.window.orderOut(nil)
            CATransaction.flush()
            return proceed
        }
    }
}
