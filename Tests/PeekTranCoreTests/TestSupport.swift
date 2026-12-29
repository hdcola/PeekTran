import Foundation
@testable import PeekTranCore

func makeTestDefaults() -> UserDefaults {
    let suite = "PeekTranTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return defaults
}

func httpResponse(_ status: Int, _ body: String) -> (Data, URLResponse) {
    (Data(body.utf8), HTTPURLResponse(url: URL(string: "https://x.test")!, statusCode: status, httpVersion: nil, headerFields: nil)!)
}

/// Collects the requests a fake transport saw.
final class Captured: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URLRequest] = []
    var requests: [URLRequest] { lock.withLock { stored } }
    var request: URLRequest? { requests.last }
    func append(_ request: URLRequest) { lock.withLock { stored.append(request) } }
}

struct MissingBody: Error {}

func bodyJSON(_ request: URLRequest) throws -> [String: Any] {
    guard let data = request.httpBody,
          let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw MissingBody() }
    return object
}
