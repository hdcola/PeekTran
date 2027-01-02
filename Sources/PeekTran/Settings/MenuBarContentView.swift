import AppKit
import PeekTranCore
import SwiftUI

/// Content of the menu bar popover (`MenuBarExtra` in `.window` style) —
/// PeekTran has no Dock icon (`LSUIElement`), so this is the app's primary
/// entry point: status of the backend, the two translate actions, Settings.
struct MenuBarContentView: View {
    @EnvironmentObject private var appDelegate: AppDelegate
    @EnvironmentObject private var settingsNavigation: SettingsNavigationState
    /// Observed so the key caps below pick up a shortcut re-recorded in Settings.
    @EnvironmentObject private var selectionController: SelectionTranslationController
    @ObservedObject var backend: TranslationBackendConfiguration
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            backendSection
            PopoverDivider()
            translateSection
            PopoverDivider()
            VStack(alignment: .leading, spacing: 0) {
                PopoverRow("Translate Document…", action: { appDelegate.documentController.showWindow() }) { EmptyView() }
                PopoverRow("Compare Two PDFs…", action: { appDelegate.showFileChooser() }) { EmptyView() }
                PopoverRow("Settings…", shortcut: "⌘,") {
                    NSApp.activate(ignoringOtherApps: true)
                    openSettings()
                }
                .keyboardShortcut(",")
                PopoverRow("Reset Panel Position", action: { selectionController.resetPanelPosition() }) { EmptyView() }
                PopoverRow("Quit PeekTran", shortcut: "⌘Q") {
                    NSApp.terminate(nil)
                }
                .keyboardShortcut("q")
            }
        }
        .padding(.vertical, 6)
        .frame(width: 300)
        .onExitCommand { dismiss() }
    }

    private var backendSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: backend.isConfigured ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(backend.isConfigured ? Color.green : Color.orange)
                Text(backend.summary)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if !backend.isConfigured {
                Text("Choose a translation backend in Settings → Translation Backend to start translating.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Set Up…") {
                    dismiss()
                    NSApp.activate(ignoringOtherApps: true)
                    settingsNavigation.selectedTab = .translation
                    openSettings()
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    /// The global shortcuts are the main way in; these tiles make the
    /// feature discoverable and show which keys to press.
    private var translateSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            PopoverSectionLabel("Translate")
            HStack(spacing: 8) {
                tile(String(localized: "Open Translation Panel"), shortcut: .translateSelection) {
                    selectionController.showPanel()
                }
                tile(String(localized: "Translate screenshot"), shortcut: .captureText) {
                    selectionController.perform(.captureText)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func tile(_ title: String, shortcut action: GlobalShortcutAction, perform: @escaping () -> Void) -> some View {
        Button {
            dismiss()
            perform()
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                if let shortcut = selectionController.shortcuts[action] {
                    KeyCap(shortcut.displayTokens.joined())
                } else {
                    KeyCap("–")
                }
                Text(title)
                    .font(.system(size: 12))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

private struct PopoverSectionLabel: View {
    let title: LocalizedStringKey
    init(_ title: LocalizedStringKey) { self.title = title }

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
    }
}

private struct PopoverDivider: View {
    var body: some View {
        Divider().padding(.horizontal, 14).padding(.vertical, 2)
    }
}

/// A menu-like row: highlighted under the pointer, the action on click,
/// optional trailing detail. Closes the popover first, like a menu item.
private struct PopoverRow<Trailing: View>: View {
    let title: Text
    let action: () -> Void
    @ViewBuilder var trailing: Trailing
    @State private var isHovered = false
    @Environment(\.dismiss) private var dismiss

    init(_ title: LocalizedStringKey, action: @escaping () -> Void, @ViewBuilder trailing: () -> Trailing) {
        self.title = Text(title)
        self.action = action
        self.trailing = trailing()
    }

    var body: some View {
        Button {
            dismiss()
            action()
        } label: {
            HStack(spacing: 8) {
                title.lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 8)
                trailing
                    .font(.system(size: 11))
                    .foregroundStyle(isHovered ? Color.white.opacity(0.85) : Color.secondary)
            }
            .font(.system(size: 13))
            .foregroundStyle(isHovered ? Color.white : Color.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isHovered ? Color.accentColor : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .onHover { isHovered = $0 }
    }
}

extension PopoverRow where Trailing == Text {
    init(_ title: LocalizedStringKey, shortcut: String, action: @escaping () -> Void) {
        self.init(title, action: action) { Text(verbatim: shortcut) }
    }
}

/// The menu bar icon. Alive for the whole app lifetime (the popover content
/// is not), so it hands the SwiftUI-only `openSettings` action to code with
/// no environment — the panel's "Open Settings…" button.
struct MenuBarLabel: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Image(nsImage: MenuBarIcon.image)
            .accessibilityLabel("PeekTran")
            .onAppear {
                SettingsNavigationState.shared.openSettingsWindow = { openSettings() }
            }
    }
}
