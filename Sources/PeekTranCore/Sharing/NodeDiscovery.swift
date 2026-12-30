import Combine
import Foundation
import Network

/// How a shared node announces itself on the local network (Bonjour).
public struct NodeAdvertisement: Equatable, Sendable {
    public static let serviceType = "_peektran._tcp"
    public static let protocolVersion = "1"
    public static let nodeIDKey = "org.hdcola.peektran.share.nodeID"

    /// The name other Macs see in their list (this Mac's name).
    public var name: String
    /// Stable per installation, so a Mac can recognise its own node in the list.
    public var nodeID: String

    public init(name: String, nodeID: String) {
        self.name = name
        self.nodeID = nodeID
    }

    /// This installation's id, made on first use.
    public static func installationID(defaults: UserDefaults = .standard) -> String {
        if let id = defaults.string(forKey: nodeIDKey), !id.isEmpty { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: nodeIDKey)
        return id
    }

    public static func defaultName() -> String {
        let name = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        let clean = ShareClientRegistry.sanitizedName(name)
        return clean.isEmpty ? "Mac" : clean
    }

    var service: NWListener.Service {
        var txt = NWTXTRecord()
        txt["v"] = Self.protocolVersion
        txt["id"] = nodeID
        return NWListener.Service(name: name, type: Self.serviceType, domain: nil, txtRecord: txt)
    }
}

/// A shared node found on the network.
public struct DiscoveredNode: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    /// The node's installation id (from its announcement), if present.
    public var nodeID: String?
    public var isThisMac: Bool
    var endpoint: NWEndpoint

    public init(name: String, nodeID: String? = nil, isThisMac: Bool = false, endpoint: NWEndpoint? = nil) {
        self.id = name + "#" + (nodeID ?? "")
        self.name = name
        self.nodeID = nodeID
        self.isThisMac = isThisMac
        self.endpoint = endpoint ?? .service(name: name, type: NodeAdvertisement.serviceType, domain: "local", interface: nil)
    }
}

public enum DiscoveryState: Equatable, Sendable {
    case idle
    case searching
    /// The search is running but has heard nothing: macOS holds Bonjour back
    /// (Local Network access never granted, or its prompt unanswered) without
    /// reporting an error, so the browser just sits "ready". This is how a
    /// missing permission is recognised: this Mac's own node should have
    /// shown up and did not.
    case blocked(String)
    /// Nothing found, and the permission cannot be ruled out as the cause.
    case noneFound
}

public enum NodeResolveError: Error, LocalizedError, Equatable {
    case unreachable(String)

    public var errorDescription: String? {
        switch self {
        case .unreachable(let name):
            return String(localized: "Can't reach “\(name)”. Check that the Mac sharing the model is on and awake, that sharing is turned on, and that you are on the same network.")
        }
    }
}

/// Looks for `_peektran._tcp` services while Settings shows the list.
/// Browsing starts and stops with the view; nothing is announced by it.
@MainActor
public final class NodeBrowser: ObservableObject {
    @Published public private(set) var nodes: [DiscoveredNode] = []
    @Published public private(set) var state: DiscoveryState = .idle

    /// How long the search may stay silent before it says so.
    public nonisolated static let defaultQuietTimeout: TimeInterval = 7

    private var browser: NWBrowser?
    private let ownID: String
    private let quietTimeout: TimeInterval
    private var quietTimer: Task<Void, Never>?
    private var expectsOwnNode = false

    public init(defaults: UserDefaults = .standard, quietTimeout: TimeInterval = NodeBrowser.defaultQuietTimeout) {
        ownID = NodeAdvertisement.installationID(defaults: defaults)
        self.quietTimeout = quietTimeout
    }

    /// `expectingOwnNode`: this Mac is sharing right now, so its own node must
    /// show up; if it does not within the quiet timeout, Bonjour is blocked.
    public func start(expectingOwnNode: Bool = false) {
        guard browser == nil else { return }
        expectsOwnNode = expectingOwnNode
        let parameters = NWParameters()
        parameters.includePeerToPeer = false
        let browser = NWBrowser(
            for: .bonjourWithTXTRecord(type: NodeAdvertisement.serviceType, domain: nil), using: parameters)
        browser.stateUpdateHandler = { [weak self] newState in
            Task { @MainActor in self?.handle(state: newState) }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in self?.update(results) }
        }
        self.browser = browser
        state = .searching
        browser.start(queue: .main)
        quietTimer = Task { [weak self, quietTimeout] in
            try? await Task.sleep(nanoseconds: UInt64(quietTimeout * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.quietPeriodEnded()
        }
    }

    private func quietPeriodEnded() {
        guard browser != nil, state == .searching else { return }
        if expectsOwnNode, !nodes.contains(where: \.isThisMac) {
            state = .blocked(String(localized: "This Mac's own shared node could not be found on the network, so no other Mac can find it either. macOS has probably not given PeekTran Local Network access: allow it in System Settings → Privacy & Security → Local Network."))
        } else if nodes.isEmpty {
            state = .noneFound
        }
    }

    /// Looks again (after the permission was changed, or a node was switched on).
    public func restart(expectingOwnNode: Bool? = nil) {
        let expecting = expectingOwnNode ?? expectsOwnNode
        stop()
        start(expectingOwnNode: expecting)
    }

    public func stop() {
        quietTimer?.cancel()
        quietTimer = nil
        browser?.cancel()
        browser = nil
        nodes = []
        state = .idle
    }

    private func handle(state newState: NWBrowser.State) {
        switch newState {
        case .failed(let error):
            browser?.cancel()
            browser = nil
            state = .blocked(Self.describe(error))
        case .waiting(let error):
            state = .blocked(Self.describe(error))
        case .ready:
            state = .searching
        default: break
        }
    }

    /// -65570 (kDNSServiceErr_PolicyDenied) is what a denied Local Network
    /// permission looks like.
    static func describe(_ error: NWError) -> String {
        if case .dns(let code) = error, code == -65570 {
            return String(localized: "Local Network access is off for PeekTran. Turn it on in System Settings → Privacy & Security → Local Network.")
        }
        return String(localized: "Can't search the network: \(error.localizedDescription)")
    }

    private func update(_ results: Set<NWBrowser.Result>) {
        var found: [DiscoveredNode] = []
        for result in results {
            guard case .service(let name, _, _, _) = result.endpoint else { continue }
            var nodeID: String?
            if case .bonjour(let txt) = result.metadata { nodeID = txt["id"] }
            found.append(DiscoveredNode(name: name, nodeID: nodeID, isThisMac: nodeID != nil && nodeID == ownID, endpoint: result.endpoint))
        }
        nodes = found.sorted { ($0.isThisMac ? 1 : 0, $0.name) < ($1.isThisMac ? 1 : 0, $1.name) }
        // Hearing anything at all means the network is not blocked.
        if !nodes.isEmpty, browser != nil { state = .searching }
    }
}

public enum NodeResolver {
    /// The IPv4 address and port behind a Bonjour service, found by opening a
    /// connection to it (and closing it again at once).
    public static func resolve(_ node: DiscoveredNode, timeout: TimeInterval = 6) async throws -> URL {
        let parameters = NWParameters.tcp
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        let connection = NWConnection(to: node.endpoint, using: parameters)
        let box = OSAllocatedUnfairLockBox()
        let name = node.name
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            let queue = DispatchQueue(label: "org.hdcola.peektran.resolve")
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    var url: URL?
                    if case .hostPort(let host, let port)? = connection.currentPath?.remoteEndpoint {
                        let text: String?
                        switch host {
                        // Not `"\(address)"`: that carries a "%en0" interface scope, which is no URL.
                        case .ipv4(let address): text = address.rawValue.map(String.init).joined(separator: ".")
                        case .name(let hostName, _): text = hostName
                        default: text = nil
                        }
                        url = text.flatMap { URL(string: "http://\($0):\(port.rawValue)") }
                    }
                    connection.cancel()
                    guard box.claim() else { return }
                    if let url { continuation.resume(returning: url) } else { continuation.resume(throwing: NodeResolveError.unreachable(name)) }
                case .failed, .waiting:
                    // `waiting` means no route right now; do not sit in it.
                    connection.cancel()
                    if box.claim() { continuation.resume(throwing: NodeResolveError.unreachable(name)) }
                default: break
                }
            }
            queue.asyncAfter(deadline: .now() + timeout) {
                connection.cancel()
                if box.claim() { continuation.resume(throwing: NodeResolveError.unreachable(name)) }
            }
            connection.start(queue: queue)
        }
    }
}
