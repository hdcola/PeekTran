import Foundation
import Network

/// The listening socket. Accepts TCP connections, refuses public sources, reads
/// one request per connection within size/time limits, hands it to
/// `ShareService`, writes the answer and closes.
public final class ShareServer: @unchecked Sendable {
    public enum StartError: Error, LocalizedError, Equatable {
        case portInUse
        case failed(String)

        public var errorDescription: String? {
            switch self {
            case .portInUse: return String(localized: "That port is already in use by another program. Pick another port.")
            case .failed(let reason): return reason
            }
        }
    }

    public static let maxConnections = 64
    /// A client has this long to deliver its whole request (slow-loris guard).
    public static let requestTimeout: TimeInterval = 15

    private let service: ShareService
    private let parser: HTTPRequestParser
    private let queue = DispatchQueue(label: "org.hdcola.peektran.share.server")
    private var listener: NWListener?
    private var openConnections = 0

    public init(service: ShareService, parser: HTTPRequestParser = HTTPRequestParser()) {
        self.service = service
        self.parser = parser
    }

    /// Starts listening and returns the bound port. `port` 0 picks a free one;
    /// `loopbackOnly` restricts the socket to this Mac (tests); `advertise`
    /// announces the node over Bonjour for as long as the listener lives.
    public func start(port: UInt16, loopbackOnly: Bool = false, advertise: NodeAdvertisement? = nil) async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        if loopbackOnly { parameters.requiredInterfaceType = .loopback }
        let listener: NWListener
        do {
            if port == 0 {
                listener = try NWListener(using: parameters)
            } else if let nwPort = NWEndpoint.Port(rawValue: port) {
                listener = try NWListener(using: parameters, on: nwPort)
            } else {
                throw StartError.failed(String(localized: "Invalid port"))
            }
        } catch let error as StartError {
            throw error
        } catch {
            throw Self.map(error)
        }
        // Announce on the local network only while this listener runs.
        if let advertise { listener.service = advertise.service }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        self.listener = listener
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            let resumed = OSAllocatedUnfairLockBox()
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if resumed.claim() { continuation.resume(returning: listener.port?.rawValue ?? port) }
                case .failed(let error):
                    listener.cancel()
                    if resumed.claim() { continuation.resume(throwing: Self.map(error)) } else { self?.listener = nil }
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    private static func map(_ error: Error) -> StartError {
        if let nw = error as? NWError, case .posix(let code) = nw, code == .EADDRINUSE { return .portInUse }
        return .failed(error.localizedDescription)
    }

    // MARK: - Connections

    private func accept(_ connection: NWConnection) {
        guard openConnections < Self.maxConnections else {
            connection.cancel()
            return
        }
        openConnections += 1
        let source = Self.address(of: connection.endpoint)
        connection.stateUpdateHandler = { [weak self] state in
            if case .cancelled = state { self?.queue.async { self?.openConnections -= 1 } }
        }
        connection.start(queue: queue)
        guard EndpointSecurity.isAllowedSource(source) else {
            service.recordRefusal(status: 403, source: source, note: "public source")
            send(HTTPResponse.error(403, "This node only accepts connections from this Mac, the local network and Tailscale.", code: "forbidden_source"), on: connection)
            return
        }
        let timeout = DispatchWorkItem { connection.cancel() }
        queue.asyncAfter(deadline: .now() + Self.requestTimeout, execute: timeout)
        read(connection, buffer: Data(), source: source, sentContinue: false, timeout: timeout)
    }

    private func read(_ connection: NWConnection, buffer: Data, source: String, sentContinue: Bool, timeout: DispatchWorkItem) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            switch self.parser.parse(buffer) {
            case .request(let request):
                timeout.cancel()
                let work = Task {
                    switch await self.service.respondStreaming(to: request, from: source) {
                    case .whole(let response):
                        self.send(response, on: connection)
                    case .stream(let head, let chunks):
                        await self.sendStream(head: head, chunks: chunks, on: connection)
                    }
                }
                self.cancelWhenClientHangsUp(connection, work: work)
            case .reject(let status, let message):
                timeout.cancel()
                self.service.recordRefusal(status: status, source: source, note: "malformed or oversized request")
                self.send(.error(status, message, code: "bad_request"), on: connection)
            case .needMore(let expectContinue):
                if error != nil || isComplete {
                    timeout.cancel()
                    connection.cancel()
                    return
                }
                var sent = sentContinue
                if expectContinue, !sent {
                    sent = true
                    connection.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .contentProcessed { _ in })
                }
                self.read(connection, buffer: buffer, source: source, sentContinue: sent, timeout: timeout)
            }
        }
    }

    private func send(_ response: HTTPResponse, on connection: NWConnection) {
        connection.send(content: response.serialized(), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    /// Writes a streamed answer chunk by chunk. A write that fails (the client
    /// is gone) stops reading `chunks`, which cancels the model run behind it.
    private func sendStream(head: HTTPResponse, chunks: AsyncStream<Data>, on connection: NWConnection) async {
        func write(_ data: Data, final: Bool = false) async -> Bool {
            await withCheckedContinuation { continuation in
                // Every write is a complete message: Network finishes one context
                // before it starts the next, so an open `.defaultMessage` would
                // hold the final write (and the end of the stream) back.
                connection.send(
                    content: data, contentContext: final ? .finalMessage : .defaultMessage, isComplete: true,
                    completion: .contentProcessed { continuation.resume(returning: $0 == nil) })
            }
        }
        guard await write(head.streamingHead()) else {
            connection.cancel()
            return
        }
        for await chunk in chunks {
            if Task.isCancelled { break }
            guard await write(HTTPResponse.chunk(chunk)) else {
                connection.cancel()
                return
            }
        }
        if !Task.isCancelled { _ = await write(HTTPResponse.finalChunk, final: true) }
        connection.cancel()
    }

    /// Once the request is read the client has nothing more to say; hearing
    /// the connection end (or fail) means it gave up, so `work` — and with it
    /// any model run — is cancelled instead of finishing for nobody.
    private func cancelWhenClientHangsUp(_ connection: NWConnection, work: Task<Void, Never>) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] _, _, isComplete, error in
            if error != nil || isComplete {
                work.cancel()
                connection.cancel()
            } else {
                self?.cancelWhenClientHangsUp(connection, work: work)
            }
        }
    }

    static func address(of endpoint: NWEndpoint) -> String {
        guard case .hostPort(let host, _) = endpoint else { return "" }
        switch host {
        case .ipv4(let address): return "\(address)"
        case .ipv6(let address):
            if address.isIPv4Mapped, let v4 = address.asIPv4 { return "\(v4)" }
            return "\(address)"
        case .name(let name, _): return name
        @unknown default: return ""
        }
    }
}

/// One-shot flag shared between the listener's state callbacks.
final class OSAllocatedUnfairLockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool { lock.withLock { if done { return false }; done = true; return true } }
}
