import PeekTranCore
import SwiftUI

/// Settings' "Model Library" tab — the local translation models that can be
/// downloaded, which one is in use, and how to remove them.
struct ModelLibraryView: View {
    @ObservedObject var backend: TranslationBackendConfiguration
    @AppStorage(LocalModelPreloadPreference.key) private var preloadsModel = true

    var body: some View {
        Form {
            if backend.needsNewModelDownload {
                Section {
                    SettingsFormNote(text: String(localized: "HY-MT3 replaces HY-MT1.5 as the local model. Download an HY-MT3 model below to keep translating on this Mac."))
                }
            }
            Section {
                ForEach(LocalModelCatalog.variants) { variant in
                    LocalModelCard(backend: backend, variant: variant)
                }
            } header: {
                Text("Local translation models")
            } footer: {
                Text("HY-MT3 runs entirely on this Mac: the text you translate is never sent anywhere. A model is downloaded once from Hugging Face and verified (SHA-256) before use.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Section {
                SettingsFormRow(
                    title: "Load the local model in the background",
                    subtitle: "Shortly after PeekTran starts, and when you press a shortcut, the local model is loaded so the first translation is not slow. Only used when the Local model backend is selected or Model Sharing is on. It keeps about 1–2 GB of memory in use until you quit PeekTran."
                ) {
                    Toggle("Load the local model in the background", isOn: $preloadsModel)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }
            if !backend.legacyModelsOnDisk.isEmpty {
                Section {
                    ForEach(backend.legacyModelsOnDisk) { variant in
                        LegacyModelRow(backend: backend, variant: variant)
                    }
                } header: {
                    Text("Previous models")
                } footer: {
                    Text("HY-MT1.5 is no longer used. These files are still on this Mac and take up disk space; delete them when you no longer need them.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            if backend.kind != .localModel {
                Section {
                    SettingsFormNote(text: String(localized: "The Custom API backend is selected, so these models are not used. Switch in Settings → Translation Backend."))
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// An HY-MT1.5 file left over from an earlier version: shown only while it is
/// on disk, so it can be deleted (never removed silently).
private struct LegacyModelRow: View {
    @ObservedObject var backend: TranslationBackendConfiguration
    let variant: ModelVariant
    @State private var confirmingDelete = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(variant.displayName).font(.system(size: 13, weight: .semibold))
                Text("About \(variant.approximateSizeMB) MB on disk").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Delete…") { confirmingDelete = true }
        }
        .padding(.vertical, 4)
        .confirmationDialog("Delete \(variant.displayName)?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive) {
                try? backend.downloads.deleteCachedModel(for: variant)
                backend.objectWillChange.send()
            }
        } message: {
            Text("The file is removed from this Mac. You can download it again later.")
        }
    }
}
