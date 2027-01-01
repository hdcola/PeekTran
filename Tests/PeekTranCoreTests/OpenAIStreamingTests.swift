import Foundation
import Testing
@testable import PeekTranCore

/// Records what a fake streaming endpoint saw and plays scripted answers.
private final class FakeEndpoint: @unchecked Sendable {
    typealias Answer = @Sendable (URLRequest, Int) -> (status: Int, contentType: String, chunks: [Data], failure: Error?)

    private let lock = NSLock()
    private var seen: [URLRequest] = []
    private let answer: Answer
    init(_ answer: @escaping Answer) { self.answer = answer }

    var requests: [URLRequest] { lock.withLock { seen } }
    var streamRequests: [URLRequest] { requests.filter { (try? bodyJSON($0))?["stream"] as? Bool == true } }
    var plainRequests: [URLRequest] { requests.filter { (try? bodyJSON($0))?["stream"] as? Bool == false } }

    /// One transport for both kinds of request, like a real server.
    var transport: OpenAICompatibleTranslator.Transport {
        { [self] request in
            let count = lock.withLock { seen.append(request); return seen.count }
            let reply = answer(request, count)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: reply.status, httpVersion: nil,
                headerFields: ["Content-Type": reply.contentType])!
            if let failure = reply.failure { throw failure }
            return (reply.chunks.reduce(Data(), +), response)
        }
    }

    var streamTransport: OpenAICompatibleTranslator.StreamTransport {
        { [self] request in
            let count = lock.withLock { seen.append(request); return seen.count }
            let reply = answer(request, count)
            if let failure = reply.failure, reply.chunks.isEmpty { throw failure }
            let response = HTTPURLResponse(
                url: request.url!, statusCode: reply.status, httpVersion: nil,
                headerFields: ["Content-Type": reply.contentType])!
            let stream = AsyncThrowingStream<Data, Error> { continuation in
                for chunk in reply.chunks { continuation.yield(chunk) }
                continuation.finish(throwing: reply.failure)
            }
            return (stream, response)
        }
    }
}

private func sse(_ frames: [String]) -> [Data] { frames.map { Data("data: \($0)\n\n".utf8) } }
private func delta(_ text: String) -> String { #"{"choices":[{"index":0,"delta":{"content":"\#(text)"}}]}"# }
private let stop = #"{"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}"#
private let okBody = #"{"choices":[{"message":{"role":"assistant","content":"整段结果"},"finish_reason":"stop"}]}"#

private final class Partials: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String] = []
    var values: [String] { lock.withLock { all } }
    func add(_ text: String) { lock.withLock { all.append(text) } }
}

@Suite("Custom API streaming")
struct OpenAIStreamingTests {
    private let request = TranslationRequest(text: "Hello, world", sourceCode: "en", targetCode: "zh-CN")

    private func translator(
        _ endpoint: FakeEndpoint, baseURL: String = "https://api.test/v1", model: String = "m1",
        timeout: TimeInterval = 5, streaming: Bool = true, memory: StreamSupportMemory = StreamSupportMemory()
    ) -> OpenAICompatibleTranslator {
        OpenAICompatibleTranslator(
            baseURL: URL(string: baseURL)!, model: model, apiKey: "sk-1", timeout: timeout,
            transport: endpoint.transport, streamTransport: streaming ? endpoint.streamTransport : nil, streamSupport: memory)
    }

    private func sseEndpoint(_ frames: [String]) -> FakeEndpoint {
        FakeEndpoint { _, _ in (200, "text/event-stream", sse(frames), nil) }
    }

    @Test("partials are the text so far, in order; the return value is the final text")
    func partialsGrow() async throws {
        let endpoint = sseEndpoint([delta("你"), delta("好"), delta("，世界"), stop, "[DONE]"])
        let partials = Partials()
        let result = try await translator(endpoint).translateStreaming(request) { partials.add($0) }
        #expect(result == "你好，世界")
        #expect(partials.values == ["你", "你好", "你好，世界"])
        let sent = try #require(endpoint.requests.first)
        let body = try bodyJSON(sent)
        #expect(body["stream"] as? Bool == true)
        #expect(sent.value(forHTTPHeaderField: "Accept") == "text/event-stream")
        #expect(sent.value(forHTTPHeaderField: "Authorization") == "Bearer sk-1")
        #expect(sent.url?.absoluteString == "https://api.test/v1/chat/completions")
        #expect(endpoint.requests.count == 1)
    }

    @Test("a character split across two network chunks arrives whole")
    func multiByteAcrossChunks() async throws {
        let wire = Array((sse([delta("好🙂"), stop, "[DONE]"]).reduce(Data(), +)))
        let chunks = stride(from: 0, to: wire.count, by: 7).map { Data(wire[$0..<min($0 + 7, wire.count)]) }
        let endpoint = FakeEndpoint { _, _ in (200, "text/event-stream", chunks, nil) }
        let partials = Partials()
        let result = try await translator(endpoint).translateStreaming(request) { partials.add($0) }
        #expect(result == "好🙂")
        #expect(partials.values.allSatisfy { !$0.contains("\u{FFFD}") })
    }

    @Test("reasoning in <think> tags never reaches the partials, not even a half-written tag")
    func thinkingHidden() async throws {
        let endpoint = sseEndpoint([delta("<thi"), delta("nk>推理"), delta("</thi"), delta("nk>"), delta("译"), delta("文"), stop, "[DONE]"])
        let partials = Partials()
        let result = try await translator(endpoint).translateStreaming(request) { partials.add($0) }
        #expect(result == "译文")
        #expect(partials.values == ["译", "译文"])
    }

    @Test("a server that ignores stream:true and answers with plain JSON still works")
    func jsonInsteadOfEvents() async throws {
        let endpoint = FakeEndpoint { _, _ in (200, "application/json", [Data(okBody.utf8)], nil) }
        let partials = Partials()
        let result = try await translator(endpoint).translateStreaming(request) { partials.add($0) }
        #expect(result == "整段结果")
        #expect(partials.values == ["整段结果"])
        #expect(endpoint.requests.count == 1)
    }

    @Test("a 200 without a content type and a JSON body is read as a completion too")
    func jsonWithoutContentType() async throws {
        let endpoint = FakeEndpoint { _, _ in (200, "text/plain", [Data(okBody.utf8)], nil) }
        let result = try await translator(endpoint).translateStreaming(request) { _ in }
        #expect(result == "整段结果")
    }

    @Test("a server that rejects streaming with 400 stream_unsupported (a node from before streaming) falls back at once")
    func oldNodeFallback() async throws {
        let refusal = #"{"error":{"message":"Streaming is not supported","type":"invalid_request_error","code":"stream_unsupported"}}"#
        let endpoint = FakeEndpoint { request, _ in
            let streams = (try? bodyJSON(request))?["stream"] as? Bool == true
            return streams ? (400, "application/json", [Data(refusal.utf8)], nil) : (200, "application/json", [Data(okBody.utf8)], nil)
        }
        let partials = Partials()
        let result = try await translator(endpoint).translateStreaming(request) { partials.add($0) }
        #expect(result == "整段结果")
        #expect(partials.values == ["整段结果"])
        // One refused streaming attempt, one whole-answer request: no retries in between.
        #expect(endpoint.streamRequests.count == 1)
        #expect(endpoint.plainRequests.count == 1)
    }

    @Test("a generic 400 retries without thinking controls first, then falls back to the whole answer")
    func genericFourHundred() async throws {
        let endpoint = FakeEndpoint { request, _ in
            let streams = (try? bodyJSON(request))?["stream"] as? Bool == true
            return streams ? (400, "application/json", [Data(#"{"error":"nope"}"#.utf8)], nil) : (200, "application/json", [Data(okBody.utf8)], nil)
        }
        let result = try await translator(endpoint).translateStreaming(request) { _ in }
        #expect(result == "整段结果")
        let streamAttempts = try endpoint.streamRequests.map { try bodyJSON($0) }
        #expect(streamAttempts.count == 2)
        #expect(streamAttempts[0]["reasoning_effort"] as? String == "none")
        #expect(streamAttempts[1]["reasoning_effort"] == nil)
    }

    @Test("501 also falls back; 500 does not")
    func otherStatuses() async throws {
        let notImplemented = FakeEndpoint { request, _ in
            let streams = (try? bodyJSON(request))?["stream"] as? Bool == true
            return streams ? (501, "text/plain", [], nil) : (200, "application/json", [Data(okBody.utf8)], nil)
        }
        #expect(try await translator(notImplemented).translateStreaming(request) { _ in } == "整段结果")
        let broken = FakeEndpoint { _, _ in (500, "text/plain", [], nil) }
        await #expect(throws: TranslationError.http(500)) {
            _ = try await translator(broken).translateStreaming(request) { _ in }
        }
        #expect(broken.requests.count == 1)
    }

    @Test("a server that did not stream is remembered: the next piece goes straight to the whole-answer request")
    func remembersUnsupported() async throws {
        let refusal = #"{"error":{"code":"stream_unsupported"}}"#
        let endpoint = FakeEndpoint { request, _ in
            let streams = (try? bodyJSON(request))?["stream"] as? Bool == true
            return streams ? (400, "application/json", [Data(refusal.utf8)], nil) : (200, "application/json", [Data(okBody.utf8)], nil)
        }
        let memory = StreamSupportMemory()
        let first = translator(endpoint, memory: memory)
        _ = try await first.translateStreaming(request) { _ in }
        _ = try await first.translateStreaming(request) { _ in }
        // A new translator for a new translation shares the memory.
        _ = try await translator(endpoint, memory: memory).translateStreaming(request) { _ in }
        #expect(endpoint.streamRequests.count == 1)
        #expect(endpoint.plainRequests.count == 3)
    }

    @Test("with streaming off, translateStreaming is a plain request reported once")
    func streamingOff() async throws {
        let endpoint = FakeEndpoint { _, _ in (200, "application/json", [Data(okBody.utf8)], nil) }
        let partials = Partials()
        let result = try await translator(endpoint, streaming: false).translateStreaming(request) { partials.add($0) }
        #expect(result == "整段结果")
        #expect(partials.values == ["整段结果"])
        #expect(endpoint.streamRequests.isEmpty)
    }

    @Test("401 and 403 are the key being rejected")
    func unauthorized() async throws {
        let endpoint = FakeEndpoint { _, _ in (401, "application/json", [], nil) }
        await #expect(throws: TranslationError.unauthorized) {
            _ = try await translator(endpoint).translateStreaming(request) { _ in }
        }
        #expect(endpoint.requests.count == 1)
    }

    @Test("a refused redirect (a bare 3xx) is the https message, and plain http to a public host never sends")
    func endpointSecurity() async throws {
        let redirected = FakeEndpoint { _, _ in (307, "text/plain", [], nil) }
        await #expect(throws: TranslationError.insecureEndpoint) {
            _ = try await translator(redirected).translateStreaming(request) { _ in }
        }
        let endpoint = sseEndpoint([delta("x"), stop, "[DONE]"])
        await #expect(throws: TranslationError.insecureEndpoint) {
            _ = try await translator(endpoint, baseURL: "http://203.0.113.9/v1").translateStreaming(request) { _ in }
        }
        #expect(endpoint.requests.isEmpty)
    }

    @Test("a timeout before or during the stream is reported as a timeout; on a node it is 'can't reach'")
    func timeouts() async throws {
        let before = FakeEndpoint { _, _ in (200, "text/event-stream", [], URLError(.timedOut)) }
        await #expect(throws: TranslationError.timeout) {
            _ = try await translator(before).translateStreaming(request) { _ in }
        }
        let during = FakeEndpoint { _, _ in (200, "text/event-stream", sse([delta("你")]), URLError(.timedOut)) }
        await #expect(throws: TranslationError.timeout) {
            _ = try await translator(during).translateStreaming(request) { _ in }
        }
        let node = FakeEndpoint { _, _ in (200, "text/event-stream", [], URLError(.timedOut)) }
        await #expect(throws: TranslationError.nodeUnreachable("192.168.1.5:47821")) {
            _ = try await translator(node, baseURL: "http://192.168.1.5:47821/v1").translateStreaming(request) { _ in }
        }
    }

    @Test("a stream that stalls is cut off after the timeout (idle, not total)")
    func stalledStream() async throws {
        let transport: OpenAICompatibleTranslator.StreamTransport = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
            let stream = AsyncThrowingStream<Data, Error> { continuation in
                continuation.yield(Data("data: \(delta("你"))\n\n".utf8))
                // …and then nothing, forever.
            }
            return (stream, response)
        }
        let slow = OpenAICompatibleTranslator(
            baseURL: URL(string: "https://api.test/v1")!, model: "m", apiKey: nil, timeout: 0.3,
            streamTransport: transport, streamSupport: StreamSupportMemory())
        let partials = Partials()
        let started = Date()
        await #expect(throws: TranslationError.timeout) {
            _ = try await slow.translateStreaming(request) { partials.add($0) }
        }
        #expect(Date().timeIntervalSince(started) < 3)
        #expect(partials.values == ["你"])
    }

    @Test("a slow but steady stream is not a timeout")
    func steadyStream() async throws {
        let transport: OpenAICompatibleTranslator.StreamTransport = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
            let stream = AsyncThrowingStream<Data, Error> { continuation in
                Task {
                    // 2 s in all, longer than the timeout; the gaps are far shorter, so a busy test run cannot trip it.
                    for frame in [delta("a"), delta("b"), delta("c")] + Array(repeating: delta(""), count: 15) + [stop, "[DONE]"] {
                        try? await Task.sleep(nanoseconds: 100_000_000)
                        continuation.yield(Data("data: \(frame)\n\n".utf8))
                    }
                    continuation.finish()
                }
            }
            return (stream, response)
        }
        let steady = OpenAICompatibleTranslator(
            baseURL: URL(string: "https://api.test/v1")!, model: "m", apiKey: nil, timeout: 1.5,
            streamTransport: transport, streamSupport: StreamSupportMemory())
        #expect(try await steady.translateStreaming(request) { _ in } == "abc")
    }

    @Test("cancelling the task stops reading and closes the connection")
    func cancellation() async throws {
        let terminated = Partials()
        let transport: OpenAICompatibleTranslator.StreamTransport = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
            let stream = AsyncThrowingStream<Data, Error> { continuation in
                continuation.yield(Data("data: \(delta("你"))\n\n".utf8))
                continuation.onTermination = { _ in terminated.add("closed") }
            }
            return (stream, response)
        }
        let slow = OpenAICompatibleTranslator(
            baseURL: URL(string: "https://api.test/v1")!, model: "m", apiKey: nil, timeout: 30,
            streamTransport: transport, streamSupport: StreamSupportMemory())
        let partials = Partials()
        let task = Task { try await slow.translateStreaming(request) { partials.add($0) } }
        try await waitUntil { !partials.values.isEmpty }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        try await waitUntil { !terminated.values.isEmpty }
    }

    @Test("a connection cut mid-answer is a network error, not a truncated translation")
    func cutConnection() async throws {
        let endpoint = sseEndpoint([delta("你"), delta("好")])
        let partials = Partials()
        await #expect(throws: TranslationError.network) {
            _ = try await translator(endpoint).translateStreaming(request) { partials.add($0) }
        }
        // What was shown stays shown; the caller decides what to do with the failure.
        #expect(partials.values == ["你", "你好"])
    }

    @Test("an error event, a length cut-off and an empty answer are reported as such")
    func failures() async throws {
        let errorEvent = sseEndpoint([delta("你"), #"{"error":{"message":"boom","code":"model_error"}}"#])
        await #expect(throws: TranslationError.http(500)) {
            _ = try await translator(errorEvent).translateStreaming(request) { _ in }
        }
        let length = sseEndpoint([delta("你"), #"{"choices":[{"delta":{},"finish_reason":"length"}]}"#, "[DONE]"])
        await #expect(throws: TranslationError.truncated) {
            _ = try await translator(length).translateStreaming(request) { _ in }
        }
        let empty = sseEndpoint([stop, "[DONE]"])
        await #expect(throws: TranslationError.emptyResponse) {
            _ = try await translator(empty).translateStreaming(request) { _ in }
        }
        let nothing = FakeEndpoint { _, _ in (200, "text/event-stream", [], nil) }
        await #expect(throws: TranslationError.emptyResponse) {
            _ = try await translator(nothing).translateStreaming(request) { _ in }
        }
    }

    @Test("the PeekTran final-text field replaces the deltas when they cannot spell it")
    func finalOverride() async throws {
        let endpoint = sseEndpoint([delta("\\\"你好\\\""), #"{"choices":[{"delta":{},"finish_reason":"stop"}],"peektran":{"text":"你好"}}"#, "[DONE]"])
        let partials = Partials()
        let result = try await translator(endpoint).translateStreaming(request) { partials.add($0) }
        #expect(result == "你好")
        #expect(partials.values.last == "你好")
    }

    @Test("a plain translate() still sends stream:false")
    func plainUnchanged() async throws {
        let endpoint = FakeEndpoint { _, _ in (200, "application/json", [Data(okBody.utf8)], nil) }
        #expect(try await translator(endpoint).translate(request) == "整段结果")
        #expect(endpoint.streamRequests.isEmpty)
        #expect(endpoint.plainRequests.count == 1)
    }
}
