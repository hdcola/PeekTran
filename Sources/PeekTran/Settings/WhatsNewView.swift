import PeekTranCore
import SwiftUI

/// Shown once after an update that added something (see `WhatsNewCatalog`),
/// and on demand from Settings › About. Closing the window by any means
/// counts as seen (`AppDelegate.windowWillClose(_:)`).
struct WhatsNewView: View {
    let entries: [WhatsNewEntry]
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("What's new in PeekTran")
                            .font(.system(size: 20, weight: .semibold))
                        Text("Highlights from this update")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(entries) { entry in
                        entryCard(entry)
                    }
                }
                .padding(16)
            }
            Divider().opacity(0.5)
            HStack {
                Spacer()
                PrimaryPillButton(title: "Got It", action: onDismiss)
                    .keyboardShortcut(.defaultAction)
                // A button takes one shortcut, so Esc rides on an invisible one.
                Button("Close", action: onDismiss)
                    .keyboardShortcut(.cancelAction)
                    .opacity(0)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        // Fixed size: a hosting controller would otherwise size the window to
        // the (collapsed) scroll view.
        .frame(width: 460, height: 460)
    }

    private func entryCard(_ entry: WhatsNewEntry) -> some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: entry.icon)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 20)
                    Text(entry.title)
                        .font(.system(size: 13, weight: .semibold))
                }
                ForEach(entry.bullets, id: \.self) { bullet in
                    Text(bullet)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
        }
    }
}
