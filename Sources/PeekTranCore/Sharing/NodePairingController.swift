import Combine
import Foundation

/// The requesting Mac's pairing, as Settings shows it: pick a nearby node, show
/// the code, and on approval fill in the Custom API (address, model, and the
/// token — which goes to the Keychain, never to UserDefaults).
@MainActor
public final class NodePairingController: ObservableObject {
    public enum Phase: Equatable {
        case idle
        case connecting(String)
        /// Waiting for the owner; the same code must show on the node.
        case waiting(node: String, code: String)
        case paired(String)
        case failed(String)

        public var isBusy: Bool {
            switch self {
            case .connecting, .waiting: return true
            default: return false
            }
        }
    }

    @Published public private(set) var phase: Phase = .idle

    private let configuration: CustomAPIConfiguration
    private let client: PairingClient
    private let resolve: (DiscoveredNode) async throws -> URL
    private let deviceName: String
    private var task: Task<Void, Never>?

    public init(
        configuration: CustomAPIConfiguration, client: PairingClient = PairingClient(),
        deviceName: String = NodeAdvertisement.defaultName(),
        resolve: @escaping (DiscoveredNode) async throws -> URL = { try await NodeResolver.resolve($0) }
    ) {
        self.configuration = configuration
        self.client = client
        self.deviceName = deviceName
        self.resolve = resolve
    }

    public func pair(with node: DiscoveredNode) {
        guard !phase.isBusy else { return }
        phase = .connecting(node.name)
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let url = try await self.resolve(node)
                let token = try await self.client.pair(node: url, deviceName: self.deviceName) { code in
                    Task { @MainActor in
                        if case .connecting = self.phase { self.phase = .waiting(node: node.name, code: code) }
                    }
                }
                try Task.checkCancellation()
                if self.adopt(address: url, token: token) {
                    self.phase = .paired(node.name)
                } else {
                    self.phase = .failed(self.configuration.keySaveError ?? "")
                }
            } catch is CancellationError {
                self.phase = .idle
            } catch {
                self.phase = .failed(error.localizedDescription)
            }
        }
    }

    /// Gives up on a pairing in progress (the node is told, so its request disappears).
    public func cancel() {
        task?.cancel()
        task = nil
        if phase.isBusy { phase = .idle }
    }

    public func dismiss() {
        if !phase.isBusy { phase = .idle }
    }

    /// The token goes to the Keychain; the address and model fill the Custom API.
    /// Token first: if it cannot be saved, the settings stay as they were, so
    /// the old key is never sent to the node.
    func adopt(address: URL, token: String) -> Bool {
        guard configuration.setAPIKey(token) else { return false }
        configuration.settings.apply(preset: .peekTranNode)
        configuration.settings.baseURL = address.appendingPathComponent("v1").absoluteString
        return true
    }
}
