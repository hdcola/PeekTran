import AppKit
import PeekTranCore
import SwiftUI

/// Settings' "General" tab — permissions, the my-language / foreign-language
/// pair, reading aloud, launch options and every keyboard shortcut.
struct GeneralSettingsView: View {
    @EnvironmentObject private var selectionController: SelectionTranslationController
    @EnvironmentObject private var appDelegate: AppDelegate
    @ObservedObject var languages: LanguagePreferences
    @ObservedObject var speaker: SelectionSpeaker
    @StateObject private var loginItem = LaunchAtLoginController()
    @State private var interfaceLanguage = AppLanguage.stored()

    var body: some View {
        Form {
            PermissionsSettingsSection(controller: selectionController)
            languageSection
            ShortcutsSettingsSection(selectionController: selectionController)
            readAloudSection
            launchSection
            onboardingSection
        }
        .formStyle(.grouped)
    }

    private var languageSection: some View {
        Section {
            SettingsFormRow(
                title: String(localized: "My language"),
                subtitle: String(localized: "Your own language: foreign text is translated into it")
            ) {
                LanguagePicker(String(localized: "My language"), selection: $languages.myLanguageCode)
            }
            SettingsFormRow(
                title: String(localized: "Foreign language"),
                subtitle: String(localized: "Text in your language is translated into this one")
            ) {
                LanguagePicker(String(localized: "Foreign language"), selection: $languages.foreignLanguageCode)
            }
        } header: {
            Text("Language")
        } footer: {
            Text("In the Translation panel: ⏎ translates, ⇧⏎ inserts a line break, Esc closes.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var readAloudSection: some View {
        Section(String(localized: "Read aloud")) {
            SettingsFormRow(
                title: "Read the translation aloud when done",
                subtitle: "You can also click ▶ at the top right of the source or translation at any time to read it aloud, using the macOS system voice"
            ) {
                Toggle("Read the translation aloud when done", isOn: $speaker.autoSpeakResult)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            SettingsFormRow(title: "Reading speed") {
                HStack(spacing: 8) {
                    Slider(value: $speaker.rate, in: SelectionSpeaker.rateRange)
                        .frame(width: 140)
                        .accessibilityLabel("Reading speed")
                    Text(String(format: "%.1f×", locale: AppLanguage.formattingLocale, speaker.rate / SelectionSpeaker.defaultRate))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 32, alignment: .trailing)
                }
            }
            SettingsFormRow(
                title: "Download more voices",
                subtitle: "For more natural voices or more languages: open it, then use the menu next to “System Voice” to download"
            ) {
                Button("Open Spoken Content Settings") { selectionController.openSpokenContentSettings() }
            }
        }
    }

    private var launchSection: some View {
        Section(String(localized: "Launch")) {
            SettingsFormRow(
                title: String(localized: "Launch at login"),
                subtitle: loginItem.lastError
                    ?? (loginItem.needsApproval
                        ? String(localized: "Approve PeekTran in System Settings → General → Login Items.")
                        : String(localized: "Start PeekTran in the menu bar when you log in")),
                subtitleTint: loginItem.lastError != nil ? .red : (loginItem.needsApproval ? .orange : .secondary)
            ) {
                HStack(spacing: 8) {
                    if loginItem.needsApproval {
                        Button("Open Login Items") { loginItem.openLoginItemsSettings() }
                    }
                    Toggle("Launch at login", isOn: Binding(get: { loginItem.isEnabled }, set: { loginItem.setEnabled($0) }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }
            interfaceLanguageRow
        }
        .onAppear { loginItem.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem.refresh()
        }
    }

    /// The app's own UI language. Resolved once at launch (see `AppLanguage`),
    /// so a change only shows after a restart.
    private var interfaceLanguageRow: some View {
        let needsRestart = AppLanguage.needsRestart(stored: interfaceLanguage)
        return SettingsFormRow(
            title: String(localized: "Interface language"),
            subtitle: needsRestart
                ? String(localized: "Restart PeekTran to apply the new language.")
                : String(localized: "Language of menus and windows. Takes effect after restarting PeekTran."),
            subtitleTint: needsRestart ? .orange : .secondary
        ) {
            HStack(spacing: 8) {
                if needsRestart && AppRelauncher.canRelaunch {
                    Button("Restart Now") { AppRelauncher.relaunch() }
                }
                Picker("Interface language", selection: Binding(
                    get: { interfaceLanguage },
                    set: { interfaceLanguage = $0; AppLanguage.store($0) }
                )) {
                    Text("Follow system").tag(AppLanguage.system)
                    Text(verbatim: "English").tag(AppLanguage.english)
                    Text(verbatim: "简体中文").tag(AppLanguage.simplifiedChinese)
                    Text(verbatim: "Français").tag(AppLanguage.french)
                }
                .labelsHidden()
                .accessibilityLabel("Interface language")
                .fixedSize()
            }
        }
    }

    private var onboardingSection: some View {
        Section(String(localized: "Onboarding")) {
            SettingsFormRow(
                title: String(localized: "Re-run onboarding"),
                subtitle: String(localized: "Review permissions, the translation backend and shortcuts again; your existing settings are kept")
            ) {
                Button("Re-run") { appDelegate.showOnboarding() }
            }
        }
    }
}
