import Foundation
import Testing
@testable import PeekTranCore

@Suite("Share HTTP parsing")
struct ShareHTTPTests {
    private func raw(_ text: String) -> Data { Data(text.utf8) }
    private let parser = HTTPRequestParser(maxHeaderBytes: 512, maxBodyBytes: 100)

    @Test("a complete request is parsed, headers lowercased, query dropped")
    func parsesRequest() {
        let result = parser.parse(raw("POST /v1/chat/completions?x=1 HTTP/1.1\r\nHost: a\r\nAuthorization: Bearer abc\r\nContent-Length: 5\r\n\r\nhello"))
        guard case .request(let request) = result else { Issue.record("expected a request, got \(result)"); return }
        #expect(request.method == "POST")
        #expect(request.path == "/v1/chat/completions")
        #expect(request.headers["authorization"] == "Bearer abc")
        #expect(request.bearerToken == "abc")
        #expect(request.body == Data("hello".utf8))
    }

    @Test("partial input asks for more; a missing body waits")
    func partial() {
        #expect(parser.parse(raw("GET /health HTT")) == .needMore(expectContinue: false))
        #expect(parser.parse(raw("POST /x HTTP/1.1\r\nContent-Length: 5\r\n\r\nhe")) == .needMore(expectContinue: false))
        #expect(parser.parse(raw("POST /x HTTP/1.1\r\nContent-Length: 5\r\nExpect: 100-continue\r\n\r\n")) == .needMore(expectContinue: true))
    }

    @Test("a GET without a body is complete at the blank line")
    func getWithoutBody() {
        guard case .request(let request) = parser.parse(raw("GET /health HTTP/1.1\r\nHost: a\r\n\r\n")) else { Issue.record("not parsed"); return }
        #expect(request.path == "/health")
        #expect(request.body.isEmpty)
    }

    @Test("oversized bodies are refused from the header alone")
    func bodyLimit() {
        #expect(parser.parse(raw("POST /x HTTP/1.1\r\nContent-Length: 101\r\n\r\n")) == .reject(status: 413, message: "The request body is larger than 0 KB"))
        guard case .request = parser.parse(raw("POST /x HTTP/1.1\r\nContent-Length: 100\r\n\r\n" + String(repeating: "a", count: 100))) else {
            Issue.record("a body at the limit is allowed"); return
        }
    }

    @Test("oversized headers are refused, with or without the blank line")
    func headerLimit() {
        let big = "GET / HTTP/1.1\r\nX: " + String(repeating: "a", count: 600)
        guard case .reject(let status, _) = parser.parse(raw(big)) else { Issue.record("no reject"); return }
        #expect(status == 431)
        guard case .reject(let status2, _) = parser.parse(raw(big + "\r\n\r\n")) else { Issue.record("no reject"); return }
        #expect(status2 == 431)
    }

    @Test("malformed or unsupported requests are rejected")
    func malformed() {
        func status(_ text: String) -> Int? {
            if case .reject(let status, _) = parser.parse(raw(text)) { return status }
            return nil
        }
        #expect(status("garbage\r\n\r\n") == 400)
        #expect(status("GET / HTTP/1.1\r\nno-colon\r\n\r\n") == 400)
        #expect(status("POST / HTTP/1.1\r\nContent-Length: abc\r\n\r\n") == 400)
        #expect(status("POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\n") == 400)
        #expect(status("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n") == 411)
    }

    @Test("bearer tokens are read case-insensitively and empty ones ignored")
    func bearer() {
        #expect(HTTPRequest(method: "GET", path: "/", headers: ["authorization": "bearer t"]).bearerToken == "t")
        #expect(HTTPRequest(method: "GET", path: "/", headers: ["authorization": "Basic t"]).bearerToken == nil)
        #expect(HTTPRequest(method: "GET", path: "/", headers: ["authorization": "Bearer "]).bearerToken == nil)
        #expect(HTTPRequest(method: "GET", path: "/").bearerToken == nil)
    }

    @Test("a response is serialized with length and close")
    func serialize() throws {
        let text = String(decoding: HTTPResponse.json(200, ["a": 1]).serialized(), as: UTF8.self)
        #expect(text.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(text.contains("Content-Length: 7\r\n"))
        #expect(text.contains("Connection: close\r\n"))
        #expect(text.hasSuffix("\r\n\r\n{\"a\":1}"))
    }
}

@Suite("Share source policy")
struct ShareSourcePolicyTests {
    @Test("loopback, LAN and Tailscale sources are allowed")
    func allowed() {
        for address in ["127.0.0.1", "::1", "192.168.1.20", "10.0.0.5", "172.20.1.1", "169.254.3.3", "100.101.102.103",
                        "fe80::1%en0", "fd7a:115c:a1e0::1", "::ffff:192.168.1.9"] {
            #expect(EndpointSecurity.isAllowedSource(address), "\(address)")
        }
    }

    @Test("public sources and non-addresses are refused")
    func refused() {
        for address in ["8.8.8.8", "1.1.1.1", "100.128.0.1", "172.32.0.1", "2001:4860:4860::8888", "::ffff:8.8.8.8",
                        "", "localhost", "mac-mini.local", "example.com"] {
            #expect(!EndpointSecurity.isAllowedSource(address), "\(address)")
        }
    }
}
