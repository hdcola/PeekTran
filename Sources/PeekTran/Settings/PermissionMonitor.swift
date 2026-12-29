import AppKit
import Combine

/// One shared, cheap source of truth for the three system permissions.
///
/// Every check (`AXIsProcessTrusted`, `CGPreflight…Access`) is a TCC request
/// to the system, and the permission rows used to poll them three at a time,
/// once a second, from several views (about four TCC requests a second).
/// Now:
/// - there is a single monitor, shared by every row and window;
/// - it refreshes on events — a window showing a permission row, and the app
///   becoming active again (which is what happens when the user comes back
///   from System Settings after toggling a switch);
/// - the safety-net poll only runs while something is watching, and only
///   while some permission is still missing, every `pollInterval`.
@MainActor
final class PermissionMonitor: ObservableObject {
    static let shared = PermissionMonitor()
    static let pollInterval: Duration = .seconds(3)

    @Published private(set) var hasScreenRecording: Bool
    @Published private(set) var isAccessibilityTrusted: Bool
    @Published private(set) var hasInputMonitoring: Bool

    var allGranted: Bool { hasScreenRecording && isAccessibilityTrusted && hasInputMonitoring }

    private var watchers = 0
    private var pollTask: Task<Void, Never>?
    private var activationObserver: NSObjectProtocol?
    /// Counts real TCC reads, for tests and diagnostics.
    private(set) var refreshCount = 0

    init() {
        hasScreenRecording = ScreenFreezer.hasPermission
        isAccessibilityTrusted = SelectedTextReader.isAccessibilityTrusted
        hasInputMonitoring = DoubleCopyMonitor.hasPermission
        refreshCount = 1
    }

    /// A view calls this when it appears; balanced by `endWatching()`.
    func beginWatching() {
        watchers += 1
        refresh()
        if watchers == 1 {
            activationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        startPollingIfNeeded()
    }

    func endWatching() {
        watchers = max(0, watchers - 1)
        guard watchers == 0 else { return }
        pollTask?.cancel()
        pollTask = nil
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
            self.activationObserver = nil
        }
    }

    /// Re-reads all three; publishes only what changed, so an unchanged
    /// refresh invalidates no view.
    func refresh() {
        refreshCount += 1
        let screen = ScreenFreezer.hasPermission
        let accessibility = SelectedTextReader.isAccessibilityTrusted
        let input = DoubleCopyMonitor.hasPermission
        if hasScreenRecording != screen { hasScreenRecording = screen }
        if isAccessibilityTrusted != accessibility { isAccessibilityTrusted = accessibility }
        if hasInputMonitoring != input { hasInputMonitoring = input }
        startPollingIfNeeded()
    }

    private func startPollingIfNeeded() {
        guard watchers > 0, !allGranted, pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pollInterval)
                guard let self, !Task.isCancelled else { return }
                refresh()
                if allGranted || watchers == 0 {
                    pollTask = nil
                    return
                }
            }
        }
    }
}
