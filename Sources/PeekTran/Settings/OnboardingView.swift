import PeekTranCore
import SwiftUI

/// First-launch window: permissions → translation backend → shortcuts.
/// Everything here is also in Settings; this just walks a new user through
/// it once. Permission rows poll, so they turn green as the user grants them.
struct OnboardingView: View {
    @ObservedObject var selectionController: SelectionTranslationController
    @ObservedObject var apiConfiguration: CustomAPIConfiguration
    let onOpenTranslationSettings: () -> Void
    let onFinished: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(spacing: 6) {
                        Image(nsImage: NSApp.applicationIconImage)
                            .resizable()
                            .frame(width: 64, height: 64)
                        Text("Welcome to PeekTran").font(.system(size: 22, weight: .bold))
                        Text("Translate selected text and screenshots from anywhere on your Mac.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)

                    stepCard(number: 1, title: String(localized: "Permissions")) {
                        Form { PermissionStatusRows(controller: selectionController) }
                            .formStyle(.columns)
                        Text("All optional: without them you can still paste text into the Translation panel.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    stepCard(number: 2, title: String(localized: "Translation backend")) {
                        HStack {
                            Image(systemName: apiConfiguration.isConfigured ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(apiConfiguration.isConfigured ? Color.green : Color.orange)
                            Text(apiConfiguration.summary)
                            Spacer()
                            Button(apiConfiguration.isConfigured ? "Change…" : "Set Up…", action: onOpenTranslationSettings)
                        }
                        Text("Connect any OpenAI-compatible API (OpenAI, DeepSeek, a local Ollama, …). Local models and sharing a model between your Macs are coming later.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    stepCard(number: 3, title: String(localized: "Shortcuts")) {
                        ForEach(GlobalShortcutAction.allCases) { action in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(action.title)
                                    Text(action.subtitle).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let shortcut = selectionController.shortcuts[action] {
                                    KeycapRow(keys: shortcut.displayTokens)
                                } else {
                                    Text("Not set").foregroundStyle(.secondary)
                                }
                            }
                        }
                        Toggle("Translate on double ⌘C", isOn: $selectionController.isDoubleCopyEnabled)
                        Text("You can change all of these later in Settings → General.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(20)
            }
            Divider()
            HStack {
                Spacer()
                Button("Get Started", action: onFinished)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
    }

    private func stepCard<Content: View>(number: Int, title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("\(number)")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.accentColor))
                Text(title).font(.system(size: 14, weight: .semibold))
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
