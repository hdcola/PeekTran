import Foundation

/// The little HTTP/1.1 the shared node speaks: one request per connection,
/// `Content-Length` bodies only, `Connection: close`. Pure data in / data out
/// so it is unit-tested without a socket.
public struct HTTPRequest: Equatable, Sendable {
    public var method: String
    /// The request target with any query string removed.
    public var path: String
    /// Header names are lowercased.
    public var headers: [String: String]
    public var body: Data

    public init(method: String, path: String, headers: [String: String] = [:], body: Data = Data()) {
        self.method = method
        self.path = path
        self.headers = headers
        self.body = body
    }

    /// The token of an `Authorization: Bearer …` header.
    public var bearerToken: String? {
        guard let value = headers["authorization"] else { return nil }
        let parts = value.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return nil }
        let token = parts[1].trimmingCharacters(in: .whitespaces)
        return token.isEmpty ? nil : token
    }
}

public struct HTTPResponse: Equatable, Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public static func json(_ status: Int, _ object: Any, headers: [String: String] = [:]) -> HTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        var all = headers
        all["Content-Type"] = "application/json; charset=utf-8"
        return HTTPResponse(status: status, headers: all, body: data)
    }

    /// An OpenAI-style error body: `{"error": {"message", "type", "code"}}`.
    public static func error(_ status: Int, _ message: String, code: String, headers: [String: String] = [:]) -> HTTPResponse {
        json(status, ["error": ["message": message, "type": status >= 500 ? "server_error" : "invalid_request_error", "code": code]], headers: headers)
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 100: return "Continue"
        case 200: return "OK"
        case 202: return "Accepted"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 408: return "Request Timeout"
        case 411: return "Length Required"
        case 413: return "Payload Too Large"
        case 429: return "Too Many Requests"
        case 431: return "Request Header Fields Too Large"
        case 500: return "Internal Server Error"
        case 501: return "Not Implemented"
        case 503: return "Service Unavailable"
        default: return "Status"
        }
    }

    /// The response as it goes on the wire.
    public func serialized() -> Data {
        var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        var all = headers
        all["Content-Length"] = String(body.count)
        all["Connection"] = "close"
        for (name, value) in all.sorted(by: { $0.key < $1.key }) { head += "\(name): \(value)\r\n" }
        head += "\r\n"
        return Data(head.utf8) + body
    }
}

extension HTTPResponse {
    /// The head of a streamed answer: no `Content-Length`; the body follows as
    /// HTTP/1.1 chunks (`chunk(_:)`, then `finalChunk`).
    public func streamingHead() -> Data {
        var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        var all = headers
        all["Transfer-Encoding"] = "chunked"
        all["Connection"] = "close"
        for (name, value) in all.sorted(by: { $0.key < $1.key }) { head += "\(name): \(value)\r\n" }
        head += "\r\n"
        return Data(head.utf8)
    }

    /// `data` as one HTTP/1.1 chunk.
    public static func chunk(_ data: Data) -> Data {
        Data(String(data.count, radix: 16).utf8) + Data("\r\n".utf8) + data + Data("\r\n".utf8)
    }

    public static let finalChunk = Data("0\r\n\r\n".utf8)
}

/// Incremental parser for one request, with hard size limits so a client can
/// not make the node buffer an unbounded amount.
public struct HTTPRequestParser: Sendable {
    public static let defaultMaxHeaderBytes = 16 * 1024
    public static let defaultMaxBodyBytes = 64 * 1024

    public enum Result: Equatable, Sendable {
        /// Not enough bytes yet. `expectContinue`: the client sent
        /// `Expect: 100-continue` and waits for it before the body.
        case needMore(expectContinue: Bool)
        case request(HTTPRequest)
        /// Refuse with this status and message; the connection is then closed.
        case reject(status: Int, message: String)
    }

    public var maxHeaderBytes: Int
    public var maxBodyBytes: Int

    public init(maxHeaderBytes: Int = defaultMaxHeaderBytes, maxBodyBytes: Int = defaultMaxBodyBytes) {
        self.maxHeaderBytes = maxHeaderBytes
        self.maxBodyBytes = maxBodyBytes
    }

    private static let terminator = Data("\r\n\r\n".utf8)

    public func parse(_ buffer: Data) -> Result {
        guard let end = buffer.range(of: Self.terminator) else {
            if buffer.count > maxHeaderBytes { return .reject(status: 431, message: "Request headers are too large") }
            return .needMore(expectContinue: false)
        }
        if end.lowerBound > maxHeaderBytes { return .reject(status: 431, message: "Request headers are too large") }
        guard let head = String(data: buffer[buffer.startIndex..<end.lowerBound], encoding: .utf8) else {
            return .reject(status: 400, message: "Malformed request")
        }
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else {
            return .reject(status: 400, message: "Malformed request line")
        }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else {
                return .reject(status: 400, message: "Malformed header")
            }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }
        if let encoding = headers["transfer-encoding"], encoding.lowercased() != "identity" {
            return .reject(status: 411, message: "Send a Content-Length header; chunked uploads are not supported")
        }
        var length = 0
        if let raw = headers["content-length"] {
            guard let parsed = Int(raw), parsed >= 0 else { return .reject(status: 400, message: "Bad Content-Length") }
            length = parsed
        }
        // Refused as soon as the header says so, before the body is read.
        if length > maxBodyBytes {
            return .reject(status: 413, message: "The request body is larger than \(maxBodyBytes / 1024) KB")
        }
        let bodyStart = end.upperBound
        let available = buffer.count - (bodyStart - buffer.startIndex)
        if available < length {
            let expect = headers["expect"]?.lowercased() == "100-continue"
            return .needMore(expectContinue: expect)
        }
        let target = String(requestLine[1])
        let path = target.firstIndex(of: "?").map { String(target[..<$0]) } ?? target
        return .request(HTTPRequest(
            method: String(requestLine[0]).uppercased(), path: path, headers: headers,
            body: Data(buffer[bodyStart..<(bodyStart + length)])))
    }
}
