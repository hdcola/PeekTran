import Foundation
import Testing
@testable import PeekTranCore

@Suite("EndpointSecurity")
struct EndpointSecurityTests {
    @Test("loopback, LAN and Tailscale hosts are private")
    func privateHosts() {
        let privateHosts = [
            "localhost", "LOCALHOST", "foo.localhost", "127.0.0.1", "127.9.9.9", "::1",
            "10.0.0.5", "172.16.0.1", "172.31.255.254", "192.168.0.10", "169.254.1.1",
            "100.64.0.1", "100.100.100.100", "100.127.255.254", "my-mac.tail1234.ts.net", "ts.net",
            "printer.local", "mac-mini", "fe80::1", "fd12:3456::1", "fc00::1",
        ]
        for host in privateHosts { #expect(EndpointSecurity.isPrivateHost(host), "\(host)") }
    }

    @Test("public hosts and addresses just outside the private ranges are not")
    func publicHosts() {
        let publicHosts = [
            "api.openai.com", "example.com", "evil-ts.net.example.com", "nots.net", "8.8.8.8",
            "172.15.255.255", "172.32.0.1", "100.63.255.255", "100.128.0.0", "192.169.0.1", "11.0.0.1",
            "2001:4860:4860::8888", "fec0::1", "", "10.0.0.256",
        ]
        for host in publicHosts { #expect(!EndpointSecurity.isPrivateHost(host), "\(host)") }
    }

    @Test("https is always fine, http needs a private host, other schemes never")
    func schemes() throws {
        func url(_ s: String) throws -> URL { try #require(URL(string: s)) }
        #expect(EndpointSecurity.allows(try url("https://api.example.com/v1")))
        #expect(EndpointSecurity.allows(try url("http://192.168.1.2:8080/v1")))
        #expect(EndpointSecurity.allows(try url("http://[::1]:8080/v1")))
        #expect(EndpointSecurity.allows(try url("http://box.tailnet.ts.net/v1")))
        #expect(!EndpointSecurity.allows(try url("http://api.example.com/v1")))
        #expect(!EndpointSecurity.allows(try url("ftp://192.168.1.2/v1")))
        #expect(throws: TranslationError.insecureEndpoint) { try EndpointSecurity.validate(try url("http://api.example.com/v1")) }
        #expect(throws: Never.self) { try EndpointSecurity.validate(try url("http://100.80.1.1/v1")) }
    }

    @Test("the request layer refuses before sending anything")
    func requestLayerRefuses() async {
        let translator = OpenAICompatibleTranslator(
            baseURL: URL(string: "http://api.example.com/v1")!, model: "m", apiKey: "k", timeout: 5,
            transport: { _ in Issue.record("no request expected"); return httpResponse(200, "{}") })
        do {
            _ = try await translator.translate(TranslationRequest(text: "hi", sourceCode: "en", targetCode: "zh-CN"))
            Issue.record("expected a throw")
        } catch {
            #expect(error as? TranslationError == .insecureEndpoint)
        }
        do {
            _ = try await translator.testConnection()
            Issue.record("expected a throw")
        } catch {
            #expect(error as? TranslationError == .insecureEndpoint)
        }
    }

    @Test("plain http to a Tailscale address goes through")
    func tailscaleHTTPWorks() async throws {
        let translator = OpenAICompatibleTranslator(
            baseURL: URL(string: "http://100.90.80.70:8080/v1")!, model: "m", apiKey: nil, timeout: 5,
            transport: { _ in httpResponse(200, #"{"choices":[{"message":{"content":"ok"},"finish_reason":"stop"}]}"#) })
        #expect(try await translator.translate(TranslationRequest(text: "hi", sourceCode: "en", targetCode: "zh-CN")) == "ok")
    }
}
