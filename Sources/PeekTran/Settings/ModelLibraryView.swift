import PeekTranCore
import SwiftUI

/// Settings' "Model Library" tab — the local translation models that can be
/// downloaded, which one is in use, and how to remove them.
struct ModelLibraryView: View {
    @ObservedObject var backend: TranslationBackendConfiguration

    var body: some View {
        Form {
            Section {
                ForEach(LocalModelCatalog.variants) { variant in
                    LocalModelCard(backend: backend, variant: variant)
                }
            } header: {
                Text("Local translation models")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("HY-MT1.5 runs entirely on this Mac: the text you translate is never sent anywhere. A model is downloaded once from Hugging Face and verified (SHA-256) before use.")
                    Text("HY-MT1.5 is released under the Tencent HY Community License, which does not apply in the European Union, the United Kingdom and South Korea. If you are located there, use the Custom API backend instead.")
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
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
