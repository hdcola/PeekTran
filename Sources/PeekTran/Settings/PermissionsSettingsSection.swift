import AppKit
import SwiftUI

/// What each system permission is for, worded once so Settings and the
/// onboarding window can't drift apart.
enum PermissionCopy {
    static let screenRecording = String(localized: "Powers screenshot translation; screenshots are recognized on this Mac only and never uploaded")
    static let accessibility = String(localized: "Reads selected text in other apps; without it you can copy the selection and paste it into the Translation panel")
    static let inputMonitoring = String(localized: "Detects the double ⌘C press (only that key combination is checked, nothing else is recorded); only needed for “Translate on double ⌘C”")
}

/// The three system permissions the app asks for, as the first section of
/// Settings' General tab. Once all are granted the section folds into one
/// line, so a settled setup doesn't open Settings on a wall of "Granted" rows.
struct PermissionsSettingsSection: View {
    @ObservedObject var controller: SelectionTranslationController
    @State private var isAccessibilityTrusted = SelectedTextReader.isAccessibilityTrusted
    @State private var hasScreenRecordingPermission = ScreenFreezer.hasPermission
    @State private var hasInputMonitoringPermission = DoubleCopyMonitor.hasPermission
    @State private var showsDetails = false

    private var allGranted: Bool {
        isAccessibilityTrusted && hasScreenRecordingPermission && hasInputMonitoringPermission
    }

    var body: some View {
        Section(String(localized: "Permissions")) {
            if allGranted {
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
            if !allGranted || showsDetails {
                PermissionStatusRows(controller: controller)
            }
        }
        .task {
            while !Task.isCancelled {
                isAccessibilityTrusted = SelectedTextReader.isAccessibilityTrusted
                hasScreenRecordingPermission = ScreenFreezer.hasPermission
                hasInputMonitoringPermission = DoubleCopyMonitor.hasPermission
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

/// The three permission rows, shared by Settings and the onboarding window.
/// None of these permissions post a notification the app can observe, and
/// the user grants them in System Settings while this is on screen — so the
/// rows poll once a second to stay honest.
struct PermissionStatusRows: View {
    @ObservedObject var controller: SelectionTranslationController
    @State private var isAccessibilityTrusted = SelectedTextReader.isAccessibilityTrusted
    @State private var hasScreenRecordingPermission = ScreenFreezer.hasPermission
    @State private var hasInputMonitoringPermission = DoubleCopyMonitor.hasPermission

    var body: some View {
        Group {
            permissionRow(
                icon: "rectangle.dashed.badge.record", title: "Screen Recording",
                detail: PermissionCopy.screenRecording, isGranted: hasScreenRecordingPermission,
                open: {
                    ScreenFreezer.requestPermission()
                    controller.openScreenRecordingSettings()
                }
            )
            permissionRow(
                icon: "figure.wave", title: "Accessibility",
                detail: PermissionCopy.accessibility, isGranted: isAccessibilityTrusted,
                open: controller.openAccessibilitySettings
            )
            permissionRow(
                icon: "keyboard", title: "Input Monitoring",
                detail: PermissionCopy.inputMonitoring, isGranted: hasInputMonitoringPermission,
                open: controller.openInputMonitoringSettings
            )
        }
        .task {
            while !Task.isCancelled {
                isAccessibilityTrusted = SelectedTextReader.isAccessibilityTrusted
                hasScreenRecordingPermission = ScreenFreezer.hasPermission
                hasInputMonitoringPermission = DoubleCopyMonitor.hasPermission
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func permissionRow(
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
