import PeekTranCore
import SwiftUI

/// "Nearby shared nodes": the Macs on this network that are sharing their
/// model. Pairing asks the node's owner to confirm, then fills in Base URL and
/// API Key (stored in the Keychain). Typing the address and token by hand
/// (e.g. over Tailscale) keeps working.
struct NearbyNodesSection: View {
    @StateObject private var browser = NodeBrowser()
    @StateObject private var pairing: NodePairingController

    init(configuration: CustomAPIConfiguration) {
        _pairing = StateObject(wrappedValue: NodePairingController(configuration: configuration))
    }

    var body: some View {
        Section {
            switch browser.state {
            case .blocked(let reason):
                SettingsFormNote(text: reason, tint: .orange)
            case .idle, .searching:
                if browser.nodes.isEmpty {
                    SettingsFormNote(text: "Looking for shared nodes on this network… A Mac appears here when it has Model Sharing turned on. Over Tailscale, enter the address and token above by hand.")
                }
            }
            ForEach(browser.nodes) { node in
                SettingsFormRow(title: node.name, subtitle: node.isThisMac ? "This Mac" : nil) {
                    Button("Pair…") { pairing.pair(with: node) }
                        .disabled(pairing.phase.isBusy)
                }
            }
            pairingStatus
        } header: {
            Text("Nearby shared nodes")
        } footer: {
            Text("Pairing asks the owner of that Mac to confirm. Both screens show the same code; confirm only if they match. You then get a token of your own, kept in the Keychain, which the owner can revoke at any time.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .onAppear { browser.start() }
        .onDisappear {
            browser.stop()
            pairing.cancel()
        }
    }

    @ViewBuilder private var pairingStatus: some View {
        switch pairing.phase {
        case .idle:
            EmptyView()
        case .connecting(let name):
            HStack {
                ProgressView().controlSize(.small)
                Text("Contacting “\(name)”…")
                Spacer()
                Button("Cancel") { pairing.cancel() }
            }
        case .waiting(let name, let code):
            VStack(alignment: .leading, spacing: 8) {
                Text("Confirm on “\(name)”: its screen must show this code")
                    .font(.subheadline)
                Text(code)
                    .font(.system(size: 34, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
                    .accessibilityLabel("Pairing code \(code)")
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Waiting for approval…").foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { pairing.cancel() }
                }
            }
        case .paired(let name):
            HStack {
                Label("Paired with “\(name)”. Address and token are filled in above; press Test to check.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Spacer()
                Button("OK") { pairing.dismiss() }
            }
        case .failed(let message):
            HStack {
                Text(message).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("OK") { pairing.dismiss() }
            }
        }
    }
}
