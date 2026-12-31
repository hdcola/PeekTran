import AppKit
import Carbon.HIToolbox
import CoreGraphics
import OSLog
import PeekTranCore

/// Calls `onDoubleCopy` when the user presses ⌘C twice in quick succession in
/// another application. The applications do the copying themselves, so the
/// text is simply on the pasteboard by the time the second press lands — no
/// Accessibility read and no synthesized key event.
///
/// Watching keystrokes in other applications needs the Input Monitoring
/// permission; without it nothing is heard. The keys are heard on a dedicated
/// thread (see `CopyKeyEventTap`), so a busy main thread cannot make the
/// listener miss a press.
@MainActor
final class DoubleCopyMonitor {
    /// Time for the application to finish writing the second copy before the
    /// pasteboard is read.
    static let copySettleDelay: Duration = .milliseconds(120)

    /// The system's answer. It can read "no" while the listener works, so
    /// the UI uses `isGranted` instead.
    static var hasPermission: Bool { CGPreflightListenEventAccess() }

    /// Granted as far as the user can tell: the system says so, or the key
    /// listener is installed and hearing keys.
    static var isGranted: Bool {
        InputMonitoringStatus.isGranted(preflight: hasPermission, listenerActive: CopyKeyEventTap.isListening)
    }

    /// Whether the key listener is installed right now.
    static var isListening: Bool { CopyKeyEventTap.isListening }

    /// Shows the system's Input Monitoring prompt (macOS shows it once).
    static func requestPermission() {
        _ = CGRequestListenEventAccess()
    }

    /// Shared with the tap's thread, so everything it touches is locked.
    private final class SharedState: @unchecked Sendable {
        private let lock = NSLock()
        private var tracker = DoubleCopyTracker()
        private var frontmost: Int32?

        func setFrontmost(_ pid: Int32?) { lock.withLock { frontmost = pid } }
        func reset() { lock.withLock { tracker.reset() } }
        func handle(isCopy: Bool, time: TimeInterval) -> Bool {
            lock.withLock { tracker.handle(isCopy: isCopy, frontmostProcess: frontmost, time: time) }
        }
    }

    private let state = SharedState()
    private var installer: MonitorInstaller<CopyKeyEventTap>!
    private var activationObserver: NSObjectProtocol?
    private let onDoubleCopy: @MainActor () -> Void
    private static let log = Logger(subsystem: "org.hdcola.peektran", category: "doublecopy")

    init(onDoubleCopy: @escaping @MainActor () -> Void) {
        self.onDoubleCopy = onDoubleCopy
        state.setFrontmost(NSWorkspace.shared.frontmostApplication?.processIdentifier)
        // The tap thread must not ask NSWorkspace; it reads this instead.
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [state] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            state.setFrontmost(app?.processIdentifier)
        }
        let state = state
        let fire = onDoubleCopy
        installer = MonitorInstaller<CopyKeyEventTap>(
            install: {
                let tap = CopyKeyEventTap { isCopy, time in
                    guard state.handle(isCopy: isCopy, time: time) else { return }
                    // Only the action needs the main thread; hearing the keys never does.
                    DispatchQueue.main.async { MainActor.assumeIsolated { fire() } }
                }
                tap.start()
                Self.log.notice("double ⌘C listener started")
                return tap
            },
            remove: { $0.stop() }
        )
    }

    deinit {
        installer.stop()
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
    }

    var isRunning: Bool { installer.isInstalled }

    func start() {
        installer.start()
    }

    func stop() {
        installer.stop()
        state.reset()
    }

    /// Asks a listener that could not be installed to try again now.
    func retryInstall() {
        installer.current?.retryNow()
    }

    /// Replaces the listener with a fresh one if it is meant to be running.
    func reinstall() {
        installer.reinstall()
        state.reset()
    }
}
