import CryptoKit
import Foundation

/// The requesting side of pairing: asks a node for a token of its own, shows
/// the code, and waits for the node's owner to approve.
public struct PairingClient: Sendable {
    public enum Failure: Error, LocalizedError, Equatable {
        case unreachable(String)
        case denied
        case expired
        case busy
        case notANode
        case failed

        public var errorDescription: String? {
            switch self {
            case .unreachable(let address):
                return String(localized: "Can't reach \(address). Check that the Mac sharing the model is on and awake, that sharing is turned on, and that you are on the same network or Tailscale.")
            case .denied: return String(localized: "The owner of the node declined the pairing.")
            case .expired: return String(localized: "The pairing was not confirmed in time. Try again.")
            case .busy: return String(localized: "The node has too many pairing requests right now; try again in a minute.")
            case .notANode: return String(localized: "That address is not a PeekTran node that supports pairing. Update PeekTran on that Mac, or enter its address and token by hand.")
            case .failed: return String(localized: "Pairing failed.")
            }
        }
    }

    public var session: URLSession
    public var pollInterval: TimeInterval
    /// How long to wait for the owner, at most (the node's own limit applies too).
    public var maxWait: TimeInterval

    public init(session: URLSession = EndpointRedirectGuard.session, pollInterval: TimeInterval = 1, maxWait: TimeInterval = 150) {
        self.session = session
        self.pollInterval = pollInterval
        self.maxWait = maxWait
    }

    /// Pairs with the node at `node` (`http://host:port`). `onCode` is called
    /// once with the code to show; the token comes back after the owner approves.
    public func pair(
        node: URL, deviceName: String, onCode: @Sendable (String) -> Void
    ) async throws -> String {
        let key = Curve25519.KeyAgreement.PrivateKey()
        let publicKey = key.publicKey.rawRepresentation
        let started: [String: Any] = try await post(node, "pair/request", [
            "name": deviceName, "commit": PairingCrypto.commitment(for: publicKey).base64EncodedString(),
        ])
        guard let id = started["id"] as? String, let serverKeyText = started["serverKey"] as? String,
              let serverKey = Data(base64Encoded: serverKeyText), serverKey.count == 32
        else { throw Failure.notANode }
        let proof: [String: Any] = ["id": id, "key": publicKey.base64EncodedString()]
        do {
            _ = try await post(node, "pair/reveal", proof)
            onCode(PairingCrypto.code(clientKey: publicKey, serverKey: serverKey))
            let deadline = Date().addingTimeInterval(maxWait)
            while Date() < deadline {
                try await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
                let answer = try await post(node, "pair/status", proof)
                switch answer["state"] as? String {
                case "waiting": continue
                case "approved":
                    guard let text = answer["sealed"] as? String, let sealed = Data(base64Encoded: text),
                          let token = try? PairingCrypto.open(sealed: sealed, id: id, clientKey: key, serverKey: serverKey)
                    else { throw Failure.failed }
                    return token
                case "denied": throw Failure.denied
                case "expired": throw Failure.expired
                default: throw Failure.failed
                }
            }
            throw Failure.expired
        } catch {
            // Gave up, was cancelled, or failed: tell the node so the request disappears.
            // (An unstructured task: this one may itself have been cancelled.)
            let client = self
            await Task { _ = try? await client.post(node, "pair/cancel", proof, timeout: 3) }.value
            throw error
        }
    }

    private func post(_ node: URL, _ path: String, _ body: [String: Any], timeout: TimeInterval = 10) async throws -> [String: Any] {
        var request = URLRequest(url: node.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            let host = node.host ?? ""
            throw Failure.unreachable(node.port.map { "\(host):\($0)" } ?? host)
        }
        guard let http = response as? HTTPURLResponse else { throw Failure.failed }
        switch http.statusCode {
        case 200..<300: break
        case 429: throw Failure.busy
        case 404, 405: throw Failure.notANode
        default: throw Failure.failed
        }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}
