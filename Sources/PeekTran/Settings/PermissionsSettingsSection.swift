import AppKit
import SwiftUI

/// What each system permission is for, worded once so Settings and the
/// onboarding window can't drift apart.
enum PermissionCopy {
    static let screenRecording = String(localized: "Powers screenshot translation; screenshots are recognized on this Mac only and never uploaded")
    static let accessibility = String(localized: "Reads selected text in other apps; without it you can copy the selection and paste it into the Translation panel")
    static let inputMonitoring = String(localized: "Detects the double ⌘C press (only that key combination is checked, nothing else is recorded); only needed for “Translate on double ⌘C”")
    static let inputMonitoringNotListening = String(localized: "Double ⌘C is on but the key listener could not start; grant Input Monitoring, and if PeekTran is not in the list, add it with +")
}

/// The three system permissions the app asks for, as the first section of
/// Settings' General tab. Once all are granted the section folds into one
/// line, so a settled setup doesn't open Settings on a wall of "Granted" rows.
struct PermissionsSettingsSection: View {
    @ObservedObject var controller: SelectionTranslationController
    @ObservedObject private var monitor = PermissionMonitor.shared
    @State private var showsDetails = false

    var body: some View {
        Section(String(localized: "Permissions")) {
            if monitor.allGranted {
                LabeledContent {
                    Button(showsDetails ? LocalizedStringKey("Hide Details") : "Show Details") { showsDetails.toggle() }
                } label: {
                    Label {
                        Text("All permissions granted")
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                }
            }
            if !monitor.allGranted || showsDetails {
                PermissionStatusRows(controller: controller)
            }
        }
        .onAppear { monitor.beginWatching() }
        .onDisappear { monitor.endWatching() }
    }
}

/// The three permission rows, shared by Settings and the onboarding window.
/// State comes from the shared `PermissionMonitor` (event-driven, with a slow
/// safety-net poll while something is still missing) — rows no longer poll
/// the system on their own.
struct PermissionStatusRows: View {
    @ObservedObject var controller: SelectionTranslationController
    @ObservedObject private var monitor = PermissionMonitor.shared
    /// Stacked rows are left-aligned and fill the width (onboarding cards);
    /// the default is for a grouped Settings `Form`.
    var stacked = false

    var body: some View {
        rows
            .onAppear { monitor.beginWatching() }
            .onDisappear { monitor.endWatching() }
    }

    @ViewBuilder
    private var rows: some View {
        if stacked {
            VStack(alignment: .leading, spacing: 4) { permissionList }
        } else {
            Group { permissionList }
        }
    }

    @ViewBuilder
    private var permissionList: some View {
        Group {
            permissionRow(
                icon: "rectangle.dashed.badge.record", title: "Screen Recording",
                detail: PermissionCopy.screenRecording, isGranted: monitor.hasScreenRecording,
                open: controller.openScreenRecordingSettings
            )
            permissionRow(
                icon: "figure.wave", title: "Accessibility",
                detail: PermissionCopy.accessibility, isGranted: monitor.isAccessibilityTrusted,
                open: controller.openAccessibilitySettings
            )
            permissionRow(
                icon: "keyboard", title: "Input Monitoring",
                detail: inputMonitoringDetail, isGranted: monitor.hasInputMonitoring,
                open: controller.openInputMonitoringSettings
            )
        }
    }

    /// When “Translate on double ⌘C” is on but the key listener could not
    /// start, say so instead of showing only the usual description.
    private var inputMonitoringDetail: String {
        controller.isDoubleCopyEnabled && !monitor.hasInputMonitoring
            ? PermissionCopy.inputMonitoringNotListening : PermissionCopy.inputMonitoring
    }

    @ViewBuilder
    private func permissionRow(
        icon: String, title: String, detail: String, isGranted: Bool, open: @escaping () -> Void
    ) -> some View {
        if stacked {
            PermissionRow(icon: icon, title: title, detail: detail, isGranted: isGranted, open: open, inset: 0)
        } else {
            formRow(icon: icon, title: title, detail: detail, isGranted: isGranted, open: open)
        }
    }

    private func formRow(
        icon: String, title: String, detail: String, isGranted: Bool, open: @escaping () -> Void
    ) -> some View {
        LabeledContent {
            if isGranted {
                Text("Granted").foregroundStyle(.secondary)
            } else {
                Button("Grant", action: open)
            }
        } label: {
            Label {
                SettingsLabel(title: title, subtitle: detail)
            } icon: {
                Image(systemName: icon)
                    .foregroundStyle(isGranted ? Color.green : Color.orange)
            }
        }
    }
}
