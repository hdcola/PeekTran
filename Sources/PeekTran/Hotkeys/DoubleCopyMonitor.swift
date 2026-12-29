import AppKit
import Carbon.HIToolbox
import CoreGraphics
import PeekTranCore

/// Calls `onDoubleCopy` when the user presses ⌘C twice in quick succession in
/// another application. The applications do the copying themselves, so the
/// text is simply on the pasteboard by the time the second press lands — no
/// Accessibility read and no synthesized key event.
///
/// Watching keystrokes in other applications needs the Input Monitoring
/// permission; without it the global monitor is installed but never hears
/// anything.
@MainActor
final class DoubleCopyMonitor {
    /// Time for the application to finish writing the second copy before the
    /// pasteboard is read.
    static let copySettleDelay: Duration = .milliseconds(120)

    /// Caps Lock, Fn and the numeric-pad flag don't change what ⌘C means.
    private static let relevantModifiers: NSEvent.ModifierFlags = [.command, .shift, .control, .option]

    static var hasPermission: Bool { CGPreflightListenEventAccess() }

    /// Shows the system's Input Monitoring prompt (macOS shows it once).
    static func requestPermission() {
        _ = CGRequestListenEventAccess()
    }

    private var detector = DoubleCopyDetector()
    /// `nonisolated(unsafe)` only so `deinit` can unregister it; every other
    /// access is on the main actor.
    private nonisolated(unsafe) var installer: MonitorInstaller<Any>!
    private var lastFrontmostProcess: pid_t?
    private let onDoubleCopy: @MainActor () -> Void

    init(onDoubleCopy: @escaping @MainActor () -> Void) {
        self.onDoubleCopy = onDoubleCopy
        installer = MonitorInstaller<Any>(
            install: { [weak self] in
                NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
                    MainActor.assumeIsolated { self?.handle(event) }
                } as Any
            },
            remove: { NSEvent.removeMonitor($0) }
        )
    }

    deinit {
        installer.stop()
    }

    var isRunning: Bool { installer.isInstalled }

    func start() {
        installer.start()
    }

    func stop() {
        installer.stop()
        detector.reset()
    }

    /// Installs a fresh global monitor if one is meant to be running. A
    /// monitor installed during launch can be deaf although the permission is
    /// granted, so the controller calls this once launch has settled.
    func reinstall() {
        installer.reinstall()
        detector.reset()
    }

    /// The "c" of ⌘C. On a layout whose letters aren't Latin (Russian, ...)
    /// the key's character isn't "c", so the physical C key counts there; on
    /// a Latin layout the character decides, which keeps Dvorak right.
    private static func isCopyKey(_ event: NSEvent) -> Bool {
        guard let characters = event.charactersIgnoringModifiers, !characters.isEmpty else { return false }
        if characters.lowercased() == "c" { return true }
        return !characters.allSatisfy(\.isASCII) && event.keyCode == UInt16(kVK_ANSI_C)
    }

    private func handle(_ event: NSEvent) {
        guard
            !event.isARepeat,
            event.modifierFlags.intersection(Self.relevantModifiers) == .command,
            Self.isCopyKey(event)
        else {
            // Any other key between two ⌘C presses breaks the sequence.
            detector.reset()
            return
        }
        // Two copies in different applications are not a double.
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if frontmost != lastFrontmostProcess {
            detector.reset()
            lastFrontmostProcess = frontmost
        }
        if detector.registerCopy(at: event.timestamp) {
            onDoubleCopy()
        }
    }
}
