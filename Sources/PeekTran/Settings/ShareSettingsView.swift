import AppKit
import PeekTranCore
import SwiftUI

/// Settings' "Model Sharing" tab: turn this Mac into a shared node (an
/// OpenAI-compatible endpoint other PeekTrans use as their Custom API),
/// manage who may use it, and watch what it is doing.
struct ShareSettingsView: View {
    @ObservedObject var node: ShareNode
    @ObservedObject var backend: TranslationBackendConfiguration

    /// Checks that this Mac's own announcement is actually visible on the network.
    @StateObject private var selfCheck = NodeBrowser()
    @State private var newName = ""
    @State private var portText = ""
    /// The token just made — shown once, never again.
    @State private var freshToken: (name: String, token: String)?
    @State private var copiedID: String?

    var body: some View {
        Form {
            Section {
                SettingsFormRow(
                    title: "Share this Mac's model",
                    subtitle: "Lets other devices you allow translate with the local model on this Mac. Off by default."
                ) {
                    Toggle("Share this Mac's model", isOn: Binding(get: { node.isEnabled }, set: { node.setEnabled($0) }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                SettingsFormRow(title: "Status", subtitle: statusDetail, subtitleTint: statusTint) {
                    StatusPill(text: statusText, tone: statusTone)
                }
                SettingsFormRow(title: "Port", subtitle: "Other devices connect to this port. Change it if another program uses it.") {
                    TextField("Port", text: $portText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 80)
                        .multilineTextAlignment(.trailing)
                        .accessibilityLabel("Port")
                        .onSubmit(applyPort)
                        .onAppear { portText = String(node.settings.port) }
                }
                if node.isRunning, case .blocked(let reason) = selfCheck.state {
                    SettingsFormNote(text: reason, tint: .orange)
                    HStack {
                        Button("Check again") { selfCheck.restart() }
                        Button("Open Local Network settings") { LocalNetworkSettings.open() }
                    }
                }
                if node.isEnabled, !backend.isLocalModelReady {
                    SettingsFormNote(
                        text: "The local model is not downloaded yet, so requests will be refused. Download it in Settings → Model Library.",
                        tint: .orange)
                }
            } header: {
                Text("Model Sharing")
            } footer: {
                Text("Traffic is plain http, so use it on networks you trust (your home or office network, or your own Tailscale). Connections from the public internet are refused.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if node.isRunning { activitySection }
            if !node.pairingRequests.isEmpty { pairingSection }
            clientsSection
            if node.isRunning { howToSection }
            if !node.recentEvents.isEmpty { recentSection }
        }
        .formStyle(.grouped)
        .onAppear { updateSelfCheck() }
        .onChange(of: node.isRunning) { _, _ in updateSelfCheck() }
        .onDisappear { selfCheck.stop() }
    }

    private func updateSelfCheck() {
        if node.isRunning { selfCheck.restart(expectingOwnNode: true) } else { selfCheck.stop() }
    }

    // MARK: - Status

    private var statusText: String {
        switch node.state {
        case .stopped: return "Off"
        case .starting: return "Starting…"
        case .running: return node.activeRequests > 0 ? "Translating" : "Ready"
        case .failed: return "Failed"
        }
    }

    private var statusTone: StatusPill.Tone {
        switch node.state {
        case .running: return .good
        case .failed: return .warning
        default: return .neutral
        }
    }

    private var statusDetail: String? {
        if case .failed(let reason) = node.state { return reason }
        return nil
    }

    private var statusTint: Color { statusDetail == nil ? .secondary : .red }

    private var activitySection: some View {
        Section("Node status") {
            SettingsFormRow(title: "Running now") { Text("\(node.activeRequests)").monospacedDigit() }
            SettingsFormRow(title: "Waiting in line", subtitle: "Up to 8 wait; further requests are turned away with “busy”.") {
                Text("\(node.queuedRequests)").monospacedDigit()
            }
            SettingsFormRow(title: "Translations served") { Text("\(node.servedRequests)").monospacedDigit() }
            SettingsFormRow(title: "Refused", subtitle: "Wrong token, too many attempts, or not allowed.") {
                Text("\(node.refusedRequests)").monospacedDigit()
            }
        }
    }

    // MARK: - Pairing

    private var pairingSection: some View {
        Section {
            ForEach(node.pairingRequests) { request in
                VStack(alignment: .leading, spacing: 8) {
                    Text("“\(request.name)” (\(request.source)) wants to use this Mac's model")
                        .font(.subheadline.weight(.semibold))
                    Text("Approve only if the code on its screen is the same as this one.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(request.code)
                        .font(.system(size: 34, weight: .semibold, design: .monospaced))
                        .accessibilityLabel("Pairing code \(request.code)")
                    HStack {
                        Button("Codes match — approve") { node.approvePairing(request) }
                            .buttonStyle(.borderedProminent)
                        Button("Decline", role: .destructive) { node.denyPairing(request) }
                        Spacer()
                        Text(request.expiresAt, style: .timer).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("Pairing requests")
        } footer: {
            Text("Approving gives that device a token of its own, which you can revoke below at any time. A request that is not answered in two minutes is dropped.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Clients

    private var clientsSection: some View {
        Section {
            if node.clients.isEmpty {
                SettingsFormNote(text: "No clients yet. Add one for each person or device; each gets its own token, and you can revoke it at any time.")
            }
            ForEach(node.clients) { client in
                SettingsFormRow(title: client.name, subtitle: lastUsed(client)) {
                    HStack {
                        Text(client.tokenHint + "…").font(.system(.footnote, design: .monospaced)).foregroundStyle(.secondary)
                        Button("Revoke", role: .destructive) { node.revoke(client) }
                    }
                }
            }
            if let freshToken {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Token for “\(freshToken.name)” — copy it now, it is not shown again")
                        .font(.subheadline.weight(.semibold))
                    Text(freshToken.token)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                    HStack {
                        Button(copiedID == "token" ? "Copied" : "Copy token") { copy(freshToken.token, id: "token") }
                        Button("Done") { self.freshToken = nil }
                    }
                }
            }
            SettingsFormRow(title: "Add a client", subtitle: "A name to recognise it by, e.g. “Laptop”.") {
                HStack {
                    TextField("Name", text: $newName)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 150)
                        .accessibilityLabel("Client name")
                        .onSubmit(addClient)
                    Button("Add", action: addClient)
                        .disabled(ShareClientRegistry.sanitizedName(newName).isEmpty)
                }
            }
        } header: {
            Text("Clients")
        }
    }

    private func lastUsed(_ client: ShareClient) -> String {
        guard let used = client.lastUsedAt else { return String(localized: "Never used") }
        return String(localized: "Last used \(used.formatted(.relative(presentation: .named)))")
    }

    private func addClient() {
        guard let created = node.addClient(named: newName) else { return }
        freshToken = (created.client.name, created.token)
        copiedID = nil
        newName = ""
    }

    // MARK: - How to connect

    private var howToSection: some View {
        Section {
            ForEach(node.connectionURLs(), id: \.self) { url in
                SettingsFormRow(title: url) {
                    Button(copiedID == url ? "Copied" : "Copy") { copy(url, id: url) }
                }
            }
            SettingsFormNote(text: "Other PeekTrans on this network find this Mac automatically: on the other Mac, Settings → Translation Backend → Custom API → Service “PeekTran shared node” lists it under Nearby shared nodes; press Pair and approve here. To connect by hand instead (for example over Tailscale), paste one of these addresses as Base URL and the client's token as API Key. For a Mac outside your network, use its Tailscale address (100.x.y.z or name.ts.net) the same way.")
        } header: {
            Text("Connect from another device")
        }
    }

    // MARK: - Recent

    private var recentSection: some View {
        Section {
            ForEach(node.recentEvents.prefix(8)) { event in
                HStack {
                    Text(event.time, style: .time).monospacedDigit().foregroundStyle(.secondary)
                    Text("\(event.method) \(event.path)").font(.system(.footnote, design: .monospaced))
                    Spacer()
                    if let name = event.clientName { Text(name).foregroundStyle(.secondary) }
                    Text("\(event.status)").monospacedDigit().foregroundStyle(event.status == 200 ? Color.green : Color.orange)
                }
            }
        } header: {
            Text("Recent requests")
        } footer: {
            Text("Only the time, client and result are shown. The text that others translate is never logged or stored.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Helpers

    private func applyPort() {
        if let port = Int(portText.trimmingCharacters(in: .whitespaces)), ShareSettings.portRange.contains(port) {
            node.setPort(port)
        }
        portText = String(node.settings.port)
    }

    private func copy(_ text: String, id: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedID = id
    }
}
