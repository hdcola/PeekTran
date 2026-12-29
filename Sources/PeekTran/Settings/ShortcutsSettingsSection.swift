import SwiftUI

/// "Shortcuts" — every key that starts something is set here: the global
/// shortcuts (translate selection, translate screenshot) and double ⌘C.
struct ShortcutsSettingsSection: View {
    @ObservedObject var selectionController: SelectionTranslationController

    var body: some View {
        Section {
            ForEach(GlobalShortcutAction.allCases) { action in
                ShortcutRecorderRow(controller: selectionController, action: action)
            }
            SettingsFormRow(
                title: "Translate on double ⌘C",
                subtitle: "After selecting text in another app, press ⌘C twice quickly to translate what you just copied; requires the “Input Monitoring” permission"
            ) {
                Toggle("Translate on double ⌘C", isOn: $selectionController.isDoubleCopyEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
        } header: {
            Text("Shortcuts")
        } footer: {
            Text("macOS does not tell PeekTran when another app already uses the same shortcut, so a shortcut can show as set yet do nothing. If one doesn't respond, another app probably owns it; pick a different combination.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}
