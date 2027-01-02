import PeekTranCore
import SwiftUI

/// Settings' "Translation Backend" tab — pick exactly one backend: a local
/// model on this Mac, or a custom OpenAI-compatible API (which is also how a
/// node shared by another PeekTran will be used), or Apple's built-in Translation.
struct TranslationSettingsView: View {
    @ObservedObject var backend: TranslationBackendConfiguration
    @ObservedObject var configuration: CustomAPIConfiguration
    @ObservedObject var pairing: NodePairingController
    @ObservedObject var languages: LanguagePreferences
    @EnvironmentObject private var navigation: SettingsNavigationState

    @AppStorage(StreamingPreference.key) private var streamsTranslation = true
    @State private var keyDraft = ""
    @State private var showingPrivacyNotice = false
    @State private var testing = false
    @State private var testResult: String?
    @State private var testFailed = false
    @State private var testingVision = false
    @State private var visionResult: String?
    @State private var visionFailed = false
    @State private var pendingVisionTest = false

    private var settings: CustomAPISettings { configuration.settings }

    /// Shows "off" while the selected backend cannot stream, without writing that to the
    /// saved preference; writes are ignored then, so switching back restores the user's choice.
    private var streamingToggleBinding: Binding<Bool> {
        Binding(
            get: { backend.kind.supportsStreaming && streamsTranslation },
            set: { if backend.kind.supportsStreaming { streamsTranslation = $0 } }
        )
    }

    var body: some View {
        Form {
            Section {
                SettingsFormRow(
                    title: "Backend",
                    subtitle: "Where translations come from: a model running on this Mac, the translation built into macOS (Apple Translation), or an API service. Only one is used at a time."
                ) {
                    Picker("Backend", selection: $backend.kind) {
                        ForEach(TranslationBackendKind.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .accessibilityLabel("Backend")
                    .fixedSize()
                }
                SettingsFormRow(
                    title: "Show translation as it is written",
                    subtitle: backend.kind.supportsStreaming
                        ? String(localized: "The panel fills in while the translation is being produced instead of waiting for all of it. If a custom API or shared node cannot do this, PeekTran quietly waits for the whole answer instead.")
                        : String(localized: "Apple Translation always gives the whole translation at once, so the panel shows it when it is done.")
                ) {
                    Toggle("Show translation as it is written", isOn: streamingToggleBinding)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        // A backend that cannot stream makes the switch inert in every way a
                        // reader can tell: off, dimmed, not clickable, and disabled for
                        // assistive technology. The saved preference is not touched. A new
                        // identity per state makes SwiftUI rebuild the underlying NSSwitch.
                        .disabled(!backend.kind.supportsStreaming)
                        .allowsHitTesting(backend.kind.supportsStreaming)
                        .opacity(backend.kind.supportsStreaming ? 1 : 0.4)
                        .id(backend.kind.supportsStreaming)
                }
                .disabled(!backend.kind.supportsStreaming)
            }
            switch backend.kind {
            case .localModel: localModelSections
            case .customAPI: customAPISections
            case .appleTranslation: appleTranslationSections
            }
        }
        .formStyle(.grouped)
        // The result under "Test vision" belongs to the model and address it was run against.
        .onChange(of: settings.model) { _, _ in visionResult = nil; visionFailed = false }
        .onChange(of: settings.baseURL) { _, _ in visionResult = nil; visionFailed = false }
        .alert("Text will be sent to the service you configured", isPresented: $showingPrivacyNotice) {
            Button("Continue") {
                configuration.settings.hasAcknowledgedPrivacy = true
                if pendingVisionTest { pendingVisionTest = false; runVisionTest() } else { runTest() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every piece of text you translate (not window titles or anything else) is sent to the OpenAI-compatible service configured here. With a local Ollama it never leaves this Mac.")
        }
    }

    @ViewBuilder private var localModelSections: some View {
        Section {
            if backend.needsNewModelDownload {
                SettingsFormNote(text: String(localized: "HY-MT3 replaces HY-MT1.5 as the local model. Download an HY-MT3 model below to keep translating on this Mac."))
            }
            LocalModelCard(backend: backend, variant: backend.localVariant, showsSelection: false)
            SettingsFormRow(
                title: "Model",
                subtitle: "Choose a different quantization, or delete a model, in the Model Library."
            ) {
                Button("Open Model Library…") { navigation.selectedTab = .models }
            }
        } header: {
            Text("Local model")
        } footer: {
            Text("Runs on this Mac with Tencent's HY-MT3. The text you translate never leaves it.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var appleTranslationSections: some View {
        Section {
            AppleTranslationStatusView(languages: languages)
        } header: {
            Text("Apple Translation")
        } footer: {
            Text("Uses the translation built into macOS, on this Mac; the text you translate never leaves it. The system downloads a language pack for each language the first time it is needed. Languages Apple Translation does not offer (such as Cantonese) cannot be translated with it.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var customAPISections: some View {
            Section {
                presetRow
                baseURLRow
                modelRow
                keyRow
                SettingsFormRow(
                    title: "Extra instructions",
                    subtitle: String(localized: "Up to \(CustomAPISettings.maxExtraLength) characters, added to the translation prompt; for style and terminology only, e.g. “use formal language”")
                ) {
                    TextField("Optional", text: extraBinding)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                        .accessibilityLabel("Extra instructions")
                }
                SettingsFormRow(title: "Timeout", subtitle: "Give up on a request after this long.") {
                    Stepper(
                        "\(settings.timeoutSeconds) s",
                        value: $configuration.settings.timeoutSeconds, in: CustomAPISettings.timeoutRange, step: 5
                    )
                    .fixedSize()
                }
                SettingsFormRow(
                    title: "Test connection",
                    subtitle: testResult,
                    subtitleTint: testFailed ? .red : .secondary
                ) {
                    Button(testing ? String(localized: "Testing…") : String(localized: "Test")) { requestTest() }
                        .disabled(testing || !configuration.isConfigured)
                }
                SettingsFormRow(
                    title: "Model reads images",
                    subtitle: visionSubtitle
                ) {
                    Picker("Model reads images", selection: $configuration.settings.vision) {
                        Text("Auto").tag(VisionSupport.auto)
                        Text("Yes").tag(VisionSupport.yes)
                        Text("No").tag(VisionSupport.no)
                    }
                    .labelsHidden()
                    .accessibilityLabel("Model reads images")
                    .fixedSize()
                }
                SettingsFormRow(
                    title: "Test vision",
                    subtitle: visionResult,
                    subtitleTint: visionFailed ? .red : .secondary
                ) {
                    Button(testingVision ? String(localized: "Testing…") : String(localized: "Test")) { requestVisionTest() }
                        .disabled(testingVision || !configuration.isConfigured)
                }
            } header: {
                Text("Custom API")
            } footer: {
                Text("Works with any OpenAI-compatible service. The text you translate is sent to it; with a local service such as Ollama it never leaves this Mac.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if settings.preset == .peekTranNode { NearbyNodesSection(pairing: pairing) }
    }

    private var presetRow: some View {
        SettingsFormRow(title: "Service") {
            Picker("Service", selection: Binding(
                get: { settings.preset },
                set: { configuration.settings.apply(preset: $0) }
            )) {
                ForEach(APIPreset.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .accessibilityLabel("Service")
            .fixedSize()
        }
    }

    private var baseURLRow: some View {
        SettingsFormRow(
            title: "Base URL",
            subtitle: baseURLSubtitle,
            subtitleTint: settings.usesInsecureRemoteEndpoint ? .red : (settings.usesPlainHTTPOnPrivateNetwork ? .orange : .secondary)
        ) {
            TextField("https://…/v1", text: $configuration.settings.baseURL)
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
                .accessibilityLabel("Base URL")
        }
    }

    private var baseURLSubtitle: String {
        if settings.usesInsecureRemoteEndpoint {
            return String(localized: "Not allowed: plain http can only be used for this Mac and private networks (LAN, Tailscale). Use an https:// address; nothing will be sent to this one.")
        }
        if settings.usesPlainHTTPOnPrivateNetwork {
            return String(localized: "Plain http on a private network: the text is not encrypted on the way. Fine on a network you trust.")
        }
        return String(localized: "OpenAI-compatible API; requests go to {Base URL}/chat/completions")
    }

    private var modelRow: some View {
        SettingsFormRow(title: "Model") {
            TextField("Model name", text: $configuration.settings.model)
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
                .accessibilityLabel("Model")
        }
    }

    private var keyRow: some View {
        SettingsFormRow(
            title: "API Key",
            subtitle: keySubtitle,
            subtitleTint: keyHasProblem ? .red : .secondary
        ) {
            HStack {
                // The hint goes inside the field: as the field's title it sits beside it
                // and wraps in French, squeezing the field.
                SecureField(
                    "API Key", text: $keyDraft,
                    prompt: Text(configuration.hasAPIKey ? "Saved" : "Paste, then press Return")
                )
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 170)
                .accessibilityLabel("API Key")
                .onSubmit(saveKey)
                Button("Save", action: saveKey)
                    .disabled(keyDraft.isEmpty)
                if configuration.keyAccessDeclined {
                    Button("Allow Access") { configuration.requestKeyAccess() }
                }
                if configuration.hasAPIKey {
                    Button("Clear") { configuration.setAPIKey(nil) }
                }
            }
        }
    }

    /// `TranslationError.keyAccessDenied` for this page, where the button is at hand.
    private var keyDeniedHint: String {
        String(localized: "PeekTran was not allowed to read the saved API Key. The Key is still saved. Press “Allow Access”.")
    }

    private var keyHasProblem: Bool {
        configuration.keySaveError != nil || configuration.keyAccessDeclined || configuration.keyRejected
    }

    private var keySubtitle: String {
        if let error = configuration.keySaveError { return error }
        if configuration.keyAccessDeclined { return keyDeniedHint }
        if configuration.keyRejected { return String(localized: "The service rejected this Key (401/403); please check it.") }
        if settings.isLocalEndpoint { return String(localized: "A local service (such as Ollama) does not need a Key; the Key is stored in the Keychain.") }
        return String(localized: "Stored in the Keychain; the full value is not shown.")
    }

    private var extraBinding: Binding<String> {
        Binding(
            get: { settings.extra },
            set: { configuration.settings.extra = String($0.prefix(CustomAPISettings.maxExtraLength)) }
        )
    }

    private func saveKey() {
        guard !keyDraft.isEmpty else { return }
        if configuration.setAPIKey(keyDraft) { keyDraft = "" }
    }

    private func requestTest() {
        if !settings.hasAcknowledgedPrivacy, !settings.isLocalEndpoint {
            showingPrivacyNotice = true
        } else {
            runTest()
        }
    }

    private var visionSubtitle: String {
        _ = configuration.visionTestRevision
        switch settings.vision {
        case .yes: return String(localized: "Layout-preserving PDF translation will send page images to this model.")
        case .no: return String(localized: "This model is never sent images.")
        case .auto:
            switch configuration.lastVisionTest {
            case true?: return String(localized: "Auto: the last test passed.")
            case false?: return String(localized: "Auto: the last test failed, so images are not used.")
            case nil: return String(localized: "Auto: not tested yet, so images are not used. Press Test below.")
            }
        }
    }

    private func requestVisionTest() {
        if !settings.hasAcknowledgedPrivacy, !settings.isLocalEndpoint {
            pendingVisionTest = true
            showingPrivacyNotice = true
        } else {
            runVisionTest()
        }
    }

    private func runVisionTest() {
        testingVision = true
        visionResult = nil
        Task {
            let outcome = await configuration.testVision()
            testingVision = false
            visionFailed = outcome != .passed
            switch outcome {
            case .passed: visionResult = String(localized: "The model read the test picture.")
            case .wrongAnswer: visionResult = String(localized: "The service answered, but the model did not read the picture. It probably cannot see images.")
            case .imageRejected: visionResult = String(localized: "The service refused a request with an image. This model or service does not take images.")
            case .unauthorized: visionResult = String(localized: "The key was refused.")
            case .timeout: visionResult = String(localized: "Failed: \(TranslationError.timeout.message)")
            case .networkError: visionResult = String(localized: "Could not reach the service.")
            case .otherError: visionResult = String(localized: "The test failed.")
            case .keyUnavailable: visionResult = keyDeniedHint
            }
        }
    }

    private func runTest() {
        testing = true
        testResult = nil
        Task {
            let result = await configuration.testConnection()
            testing = false
            switch result {
            case .success(let elapsed):
                testFailed = false
                testResult = String(format: String(localized: "Connected in %.1f s"), locale: AppLanguage.formattingLocale, elapsed)
            case .failure(let error):
                testFailed = true
                testResult = error == .keyAccessDenied ? keyDeniedHint : String(localized: "Failed: \(error.message)")
            }
        }
    }
}
