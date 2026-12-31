import Foundation

/// Owns one installed global event monitor and can reinstall it.
///
/// A global `NSEvent` monitor installed while the process is not yet fully
/// launched (or before the system's permission service has caught up) can stay
/// deaf even though the Input Monitoring permission reads as granted — the
/// double ⌘C switch looked on but did nothing until it was toggled off and on.
/// Reinstalling is the cure, so it is a first-class, idempotent operation: it
/// does nothing while the monitor is meant to be off.
public final class MonitorInstaller<Token> {
    private let install: () -> Token
    private let remove: (Token) -> Void
    private var token: Token?
    /// How many times a monitor has been installed (for tests and logs).
    public private(set) var installCount = 0

    public init(install: @escaping () -> Token, remove: @escaping (Token) -> Void) {
        self.install = install
        self.remove = remove
    }

    public var isInstalled: Bool { token != nil }

    /// The installed monitor, if any.
    public var current: Token? { token }

    /// Installs the monitor unless one is already installed.
    public func start() {
        guard token == nil else { return }
        token = install()
        installCount += 1
    }

    public func stop() {
        guard let current = token else { return }
        remove(current)
        token = nil
    }

    /// Replaces an installed monitor with a fresh one; no-op while stopped.
    public func reinstall() {
        guard token != nil else { return }
        stop()
        start()
    }
}
