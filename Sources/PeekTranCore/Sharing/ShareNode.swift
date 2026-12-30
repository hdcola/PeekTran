import Combine
import Darwin
import Foundation

/// Whether this Mac is sharing its model, and the listening port.
public struct ShareSettings: Equatable, Sendable {
    public static let enabledKey = "org.hdcola.peektran.share.enabled"
    public static let portKey = "org.hdcola.peektran.share.port"
    public static let defaultPort: UInt16 = 47821
    public static let portRange: ClosedRange<Int> = 1024...65535

    /// Off until the user turns it on.
    public var isEnabled = false
    public var port: UInt16 = ShareSettings.defaultPort

    public init() {}

    public static func load(from defaults: UserDefaults = .standard) -> ShareSettings {
        var settings = ShareSettings()
        settings.isEnabled = defaults.bool(forKey: enabledKey)
        if let port = defaults.object(forKey: portKey) as? Int, portRange.contains(port) { settings.port = UInt16(port) }
        return settings
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(isEnabled, forKey: Self.enabledKey)
        defaults.set(Int(port), forKey: Self.portKey)
    }
}

public enum ShareNodeState: Equatable, Sendable {
    case stopped
    case starting
    case running(port: UInt16)
    case failed(String)
}

/// The shared node as Settings sees it: switch, port, clients, live status.
/// Owns the `ShareServer`; the server only runs while the switch is on.
@MainActor
public final class ShareNode: ObservableObject {
    public static let recentLimit = 30

    @Published public private(set) var settings: ShareSettings
    @Published public private(set) var state: ShareNodeState = .stopped
    @Published public private(set) var clients: [ShareClient]
    @Published public private(set) var activeRequests = 0
    @Published public private(set) var queuedRequests = 0
    @Published public private(set) var servedRequests = 0
    @Published public private(set) var refusedRequests = 0
    @Published public private(set) var recentEvents: [ShareEvent] = []
    /// Devices asking to pair, waiting for this Mac's owner to approve.
    @Published public private(set) var pairingRequests: [PairingRequestInfo] = []

    public let registry: ShareClientRegistry
    private let defaults: UserDefaults
    private let handler: ShareChatHandler
    private let streamHandler: ShareStreamHandler?
    private let loopbackOnly: Bool
    private let advertises: Bool
    private var pairing: PairingCoordinator?
    private var sweepTimer: Timer?
    private var server: ShareServer?
    private var startTask: Task<Void, Never>?
    /// Bumped on every start/stop so a late answer from an old start is ignored.
    private var generation = 0

    public init(
        defaults: UserDefaults = .standard, registry: ShareClientRegistry? = nil, loopbackOnly: Bool = false,
        advertises: Bool? = nil, handler: @escaping ShareChatHandler, streamHandler: ShareStreamHandler? = nil
    ) {
        self.defaults = defaults
        self.registry = registry ?? ShareClientRegistry(defaults: defaults)
        self.handler = handler
        self.streamHandler = streamHandler
        self.loopbackOnly = loopbackOnly
        self.advertises = advertises ?? !loopbackOnly
        settings = ShareSettings.load(from: defaults)
        clients = self.registry.clients
    }

    public var isEnabled: Bool { settings.isEnabled }
    public var isRunning: Bool { if case .running = state { return true } else { return false } }

    /// Starts the server at launch if the user left sharing on.
    public func startIfEnabled() {
        if settings.isEnabled { start() }
    }

    public func setEnabled(_ enabled: Bool) {
        guard enabled != settings.isEnabled else { return }
        settings.isEnabled = enabled
        settings.save(to: defaults)
        enabled ? start() : stop()
    }

    /// Changes the port; a running node restarts on it.
    public func setPort(_ port: Int) {
        guard ShareSettings.portRange.contains(port), UInt16(port) != settings.port else { return }
        settings.port = UInt16(port)
        settings.save(to: defaults)
        if settings.isEnabled { stop(); start() }
    }

    public func stop() {
        generation += 1
        startTask?.cancel()
        startTask = nil
        server?.stop()
        server = nil
        sweepTimer?.invalidate()
        sweepTimer = nil
        // Unconfirmed pairing requests do not survive switching sharing off.
        pairing?.setOnChange(nil)
        pairing?.reset()
        pairing = nil
        pairingRequests = []
        clients = registry.clients
        state = .stopped
        activeRequests = 0
        queuedRequests = 0
    }

    private func start() {
        stop()
        state = .starting
        let generation = generation
        let gate = RequestGate(onChange: { [weak self] snapshot in
            Task { @MainActor in
                guard let self, self.generation == generation else { return }
                self.activeRequests = snapshot.active
                self.queuedRequests = snapshot.queued
            }
        })
        let coordinator = PairingCoordinator(registry: registry)
        coordinator.setOnChange { [weak self] in
            Task { @MainActor in self?.refreshPairing() }
        }
        pairing = coordinator
        // Lets the list empty by itself when a request times out.
        sweepTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pairing?.sweep() }
        }
        let service = ShareService(registry: registry, gate: gate, pairing: coordinator, handler: handler, streamHandler: streamHandler, onEvent: { [weak self] event in
            Task { @MainActor in self?.record(event) }
        })
        let server = ShareServer(service: service)
        self.server = server
        let port = settings.port
        let loopbackOnly = loopbackOnly
        let advertisement = advertises
            ? NodeAdvertisement(name: NodeAdvertisement.defaultName(), nodeID: NodeAdvertisement.installationID(defaults: defaults))
            : nil
        startTask = Task { [weak self] in
            do {
                let bound = try await server.start(port: port, loopbackOnly: loopbackOnly, advertise: advertisement)
                guard let self, self.generation == generation else { return }
                self.state = .running(port: bound)
            } catch {
                guard let self, self.generation == generation else { return }
                self.server = nil
                self.state = .failed(error.localizedDescription)
            }
        }
    }

    private func record(_ event: ShareEvent) {
        if event.path.hasSuffix("chat/completions"), event.status == 200 { servedRequests += 1 }
        if event.status == 401 || event.status == 403 || event.status == 429 { refusedRequests += 1 }
        recentEvents.insert(event, at: 0)
        if recentEvents.count > Self.recentLimit { recentEvents.removeLast(recentEvents.count - Self.recentLimit) }
        // A request may have stamped a client's "last used".
        clients = registry.clients
    }

    // MARK: - Pairing

    private func refreshPairing() {
        pairingRequests = pairing?.pending() ?? []
        clients = registry.clients
    }

    /// The owner confirmed the codes match: the requester gets its own token.
    public func approvePairing(_ request: PairingRequestInfo) {
        pairing?.approve(id: request.id)
        refreshPairing()
    }

    public func denyPairing(_ request: PairingRequestInfo) {
        pairing?.deny(id: request.id)
        refreshPairing()
    }

    // MARK: - Clients

    /// Adds a client and returns its token, shown once.
    @discardableResult
    public func addClient(named name: String) -> (client: ShareClient, token: String)? {
        let created = registry.create(name: name)
        clients = registry.clients
        return created
    }

    public func revoke(_ client: ShareClient) {
        registry.revoke(id: client.id)
        clients = registry.clients
    }

    // MARK: - Addresses

    /// Base URLs other machines can try, for the status screen and "copy".
    public func connectionURLs() -> [String] {
        guard case .running(let port) = state else { return [] }
        return Self.connectionURLs(port: port)
    }

    public static func connectionURLs(port: UInt16) -> [String] {
        var urls = privateIPv4Addresses().map { "http://\($0):\(port)/v1" }
        let host = ProcessInfo.processInfo.hostName
        if host.hasSuffix(".local") { urls.append("http://\(host):\(port)/v1") }
        return urls
    }

    /// LAN and Tailscale IPv4 addresses of this Mac (never loopback, never public).
    public static func privateIPv4Addresses() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var result: [String] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  Int32(entry.ifa_flags) & IFF_UP != 0, Int32(entry.ifa_flags) & IFF_LOOPBACK == 0
            else { continue }
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var sin = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            guard inet_ntop(AF_INET, &sin, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
            let text = String(cString: buffer)
            if EndpointSecurity.isPrivateHost(text), !result.contains(text) { result.append(text) }
        }
        return result
    }
}

extension TranslationBackendConfiguration {
    fileprivate func readyLocalModelURL() -> URL? {
        isLocalModelReady ? downloads.localURL(for: localVariant) : nil
    }

    /// The handler a shared node uses: the local model variant chosen in the
    /// Model Library, whichever backend this Mac itself translates with.
    public func makeShareHandler() -> ShareChatHandler {
        let handler = LocalModelChatHandler(runtime: runtime, modelURL: { [weak self] in
            await self?.readyLocalModelURL()
        })
        return { messages in try await handler.respond(to: messages) }
    }

    /// The streaming counterpart: the same model, reporting the answer as it grows.
    public func makeShareStreamHandler() -> ShareStreamHandler {
        let handler = LocalModelChatHandler(runtime: runtime, modelURL: { [weak self] in
            await self?.readyLocalModelURL()
        })
        return { messages, onPartial in try await handler.respondStreaming(to: messages, onPartial: onPartial) }
    }
}
