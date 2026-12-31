import Foundation
import Testing
@testable import PeekTranCore

@Suite("OpenAICompatibleTranslator")
struct OpenAICompatibleTranslatorTests {
    private let ok = #"{"choices":[{"message":{"role":"assistant","content":"你好，世界"},"finish_reason":"stop"}]}"#
    private let request = TranslationRequest(text: "Hello, world", sourceCode: "en", targetCode: "zh-CN")

    private func translator(
        baseURL: String = "https://api.test/v1", model: String = "m1", apiKey: String? = "sk-1",
        extra: String = "", timeout: TimeInterval = 30,
        transport: @escaping OpenAICompatibleTranslator.Transport
    ) -> OpenAICompatibleTranslator {
        OpenAICompatibleTranslator(
            baseURL: URL(string: baseURL)!, model: model, apiKey: apiKey, extra: extra,
            timeout: timeout, transport: transport)
    }

    @Test("the request carries model, key, temperature and the translation prompt")
    func requestShape() async throws {
        let captured = Captured()
        let result = try await translator(extra: "Use formal language.") { request in
            captured.append(request)
            return httpResponse(200, self.ok)
        }.translate(request)
        #expect(result == "你好，世界")

        let sent = try #require(captured.request)
        #expect(sent.url?.absoluteString == "https://api.test/v1/chat/completions")
        #expect(sent.httpMethod == "POST")
        #expect(sent.value(forHTTPHeaderField: "Authorization") == "Bearer sk-1")
        #expect(sent.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(sent.timeoutInterval == 30)
        let body = try bodyJSON(sent)
        #expect(body["model"] as? String == "m1")
        #expect(body["stream"] as? Bool == false)
        #expect(body["temperature"] as? Double == 0.2)
        #expect(body["max_tokens"] as? Int == "Hello, world".count * 3 + 256)
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages.map { $0["role"] } == ["system", "user"])
        #expect(messages[1]["content"] == "Hello, world")
        let system = try #require(messages[0]["content"])
        #expect(system.contains("from English into Simplified Chinese"))
        #expect(system.contains("Use formal language."))
    }

    @Test("no Authorization header without a key")
    func noKey() async throws {
        let captured = Captured()
        _ = try await translator(apiKey: nil) { request in
            captured.append(request)
            return httpResponse(200, self.ok)
        }.translate(request)
        #expect(captured.request?.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test("max tokens is capped at 8192")
    func maxTokensCap() async throws {
        let captured = Captured()
        let long = TranslationRequest(text: String(repeating: "a", count: 10_000), sourceCode: nil, targetCode: "en-US")
        _ = try await translator { request in
            captured.append(request)
            return httpResponse(200, self.ok)
        }.translate(long)
        #expect(try bodyJSON(#require(captured.request))["max_tokens"] as? Int == 8192)
    }

    @Test("thinking is switched off for ordinary services, with glm and OpenAI dialects")
    func thinkingControls() async throws {
        let generic = Captured()
        _ = try await translator { r in generic.append(r); return httpResponse(200, self.ok) }.translate(request)
        #expect(try bodyJSON(#require(generic.request))["reasoning_effort"] as? String == "none")

        let glm = Captured()
        _ = try await translator(model: "glm-4-flash") { r in glm.append(r); return httpResponse(200, self.ok) }.translate(request)
        let glmBody = try bodyJSON(#require(glm.request))
        #expect((glmBody["thinking"] as? [String: String])?["type"] == "disabled")
        #expect(glmBody["reasoning_effort"] == nil)

        let openAI = Captured()
        _ = try await translator(baseURL: "https://api.openai.com/v1", model: "gpt-4o-mini") { r in
            openAI.append(r); return httpResponse(200, self.ok)
        }.translate(request)
        let openAIBody = try bodyJSON(#require(openAI.request))
        #expect(openAIBody["max_completion_tokens"] != nil)
        #expect(openAIBody["max_tokens"] == nil)
        #expect(openAIBody["reasoning_effort"] == nil)

        let reasoning = Captured()
        _ = try await translator(baseURL: "https://api.openai.com/v1", model: "gpt-5-mini") { r in
            reasoning.append(r); return httpResponse(200, self.ok)
        }.translate(request)
        let reasoningBody = try bodyJSON(#require(reasoning.request))
        #expect(reasoningBody["reasoning_effort"] as? String == "low")
        #expect(reasoningBody["temperature"] == nil)
        #expect(reasoningBody["max_completion_tokens"] as? Int == 4096)

        // Qwen models also get the chat-template switch that actually turns thinking off.
        let qwen = Captured()
        _ = try await translator(model: "Qwen3-30B-A3B") { r in qwen.append(r); return httpResponse(200, self.ok) }.translate(request)
        let qwenBody = try bodyJSON(#require(qwen.request))
        #expect((qwenBody["chat_template_kwargs"] as? [String: Bool])?["enable_thinking"] == false)
        #expect(qwenBody["reasoning_effort"] as? String == "none")
        #expect(try bodyJSON(#require(generic.request))["chat_template_kwargs"] == nil)
    }

    @Test("a 400 retries once without the thinking controls")
    func retriesWithoutControls() async throws {
        let captured = Captured()
        let result = try await translator { request in
            captured.append(request)
            return captured.requests.count == 1 ? httpResponse(400, "{}") : httpResponse(200, self.ok)
        }.translate(request)
        #expect(result == "你好，世界")
        #expect(captured.requests.count == 2)
        #expect(try bodyJSON(captured.requests[0])["reasoning_effort"] != nil)
        #expect(try bodyJSON(captured.requests[1])["reasoning_effort"] == nil)
    }

    @Test("HTTP and transport failures map to TranslationError")
    func errorMapping() async {
        func failure(_ transport: @escaping OpenAICompatibleTranslator.Transport) async -> TranslationError? {
            do { _ = try await translator(transport: transport).translate(request); return nil }
            catch { return error as? TranslationError }
        }
        #expect(await failure { _ in httpResponse(401, "{}") } == .unauthorized)
        #expect(await failure { _ in httpResponse(403, "{}") } == .unauthorized)
        #expect(await failure { _ in httpResponse(500, "{}") } == .http(500))
        #expect(await failure { _ in throw URLError(.timedOut) } == .timeout)
        #expect(await failure { _ in throw URLError(.notConnectedToInternet) } == .network)
        #expect(await failure { _ in throw URLError(.appTransportSecurityRequiresSecureConnection) } == .insecureEndpoint)
        #expect(await failure { _ in httpResponse(200, "not json") } == .emptyResponse)
        #expect(await failure { _ in httpResponse(200, #"{"choices":[{"message":{"content":"  "}}]}"#) } == .emptyResponse)
        #expect(await failure { _ in httpResponse(200, #"{"choices":[{"message":{"content":null}}]}"#) } == .emptyResponse)
        #expect(await failure { _ in
            httpResponse(200, #"{"choices":[{"message":{"content":"half"},"finish_reason":"length"}]}"#)
        } == .truncated)
    }

    @Test("a cancelled request stays a cancellation")
    func cancellation() async {
        do {
            _ = try await translator { _ in throw URLError(.cancelled) }.translate(request)
            Issue.record("expected a throw")
        } catch {
            #expect(error is CancellationError)
        }
    }

    @Test("inline thinking is stripped from the answer")
    func stripsThinking() async throws {
        let body = #"{"choices":[{"message":{"content":"<think>hmm</think>\n你好"},"finish_reason":"stop"}]}"#
        let result = try await translator { _ in httpResponse(200, body) }.translate(request)
        #expect(result == "你好")
        #expect(OpenAICompatibleTranslator.strippingThinking("plain") == "plain")
        #expect(OpenAICompatibleTranslator.strippingThinking("<think>unterminated") == "")
        #expect(OpenAICompatibleTranslator.strippingThinking("reasoning</think>answer") == "answer")
    }

    @Test("test connection accepts a truncated reply and reports the elapsed time")
    func testConnection() async throws {
        let captured = Captured()
        let elapsed = try await translator { request in
            captured.append(request)
            return httpResponse(200, #"{"choices":[{"message":{"content":""},"finish_reason":"length"}]}"#)
        }.testConnection()
        #expect(elapsed >= 0)
        #expect(try bodyJSON(#require(captured.request))["max_tokens"] as? Int == 64)
    }

    @Test("test connection still reports a rejected key")
    func testConnectionUnauthorized() async {
        do {
            _ = try await translator { _ in httpResponse(401, "{}") }.testConnection()
            Issue.record("expected a throw")
        } catch {
            #expect(error as? TranslationError == .unauthorized)
        }
    }
}
