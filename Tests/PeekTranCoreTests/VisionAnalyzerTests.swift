import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import PeekTranCore

// Page analysis through a vision model, with a fake transport: no network, no model.

private func lines(_ n: Int = 4) -> [LayoutLine] {
    (0..<n).map { LayoutLine(id: "L\($0)", text: "Line number \($0) of the page", bounds: CGRect(x: 50, y: 700 - CGFloat($0) * 14, width: 200, height: 12), size: 10) }
}

private let tinyImage = PageImage(jpeg: Data([0xFF, 0xD8, 0xFF, 0xD9]), pixelWidth: 612, pixelHeight: 792, scale: 1, box: CGRect(x: 0, y: 0, width: 612, height: 792))

private func completion(_ content: String, usage: Bool = true) -> (Data, URLResponse) {
    let escaped = String(data: try! JSONSerialization.data(withJSONObject: [content], options: []), encoding: .utf8)!.dropFirst().dropLast()
    let usageJSON = usage ? #","usage":{"prompt_tokens":1234,"completion_tokens":56,"total_tokens":1290}"# : ""
    return httpResponse(200, #"{"choices":[{"message":{"role":"assistant","content":\#(escaped)},"finish_reason":"stop"}]\#(usageJSON)}"#)
}

struct ChatMessageWireTests {
    private func translator(_ transport: @escaping OpenAICompatibleTranslator.Transport) -> OpenAICompatibleTranslator {
        OpenAICompatibleTranslator(baseURL: URL(string: "https://api.test/v1")!, model: "m1", apiKey: "sk-1", timeout: 30, transport: transport, streamTransport: nil)
    }

    @Test func aTextOnlyRequestIsUnchanged() async throws {
        let captured = Captured()
        _ = try await translator { request in captured.append(request); return httpResponse(200, #"{"choices":[{"message":{"content":"你好"},"finish_reason":"stop"}]}"#) }
            .translate(TranslationRequest(text: "Hello", sourceCode: "en", targetCode: "zh-CN"))
        let sent = try #require(captured.request)
        let body = try bodyJSON(sent)
        // the old shape: each message is {role, content} with content a plain string
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.allSatisfy { Set($0.keys) == ["role", "content"] && $0["content"] is String })
        // byte for byte: the body as the old code built it (same keys, sorted) equals what goes out now
        let expected: [String: Any] = [
            "model": "m1", "stream": false, "max_tokens": "Hello".count * 3 + 256, "temperature": 0.2, "reasoning_effort": "none",
            "messages": TranslationPromptBuilder.messages(for: TranslationRequest(text: "Hello", sourceCode: "en", targetCode: "zh-CN")).map { ["role": $0.role, "content": $0.content] },
        ]
        let sortedNow = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let sortedOld = try JSONSerialization.data(withJSONObject: expected, options: [.sortedKeys])
        #expect(sortedNow == sortedOld)
    }

    @Test func aMessageWithAPictureGoesOutAsParts() throws {
        let client = translator { _ in httpResponse(200, "") }
        let jpeg = Data([1, 2, 3])
        let request = try client.makeRequest(messages: [.user(text: "Describe", jpeg: jpeg)], maxTokens: 10, extras: [:])
        let messages = try #require(try bodyJSON(request)["messages"] as? [[String: Any]])
        let parts = try #require(messages[0]["content"] as? [[String: Any]])
        #expect(parts[0]["type"] as? String == "text" && parts[0]["text"] as? String == "Describe")
        #expect(parts[1]["type"] as? String == "image_url")
        let url = try #require((parts[1]["image_url"] as? [String: String])?["url"])
        #expect(url == "data:image/jpeg;base64," + jpeg.base64EncodedString())
    }

    @Test func textOfAMixedMessageIsItsTextParts() {
        #expect(ChatMessage.user(text: "Hi", jpeg: Data([1])).content == "Hi")
        #expect(ChatMessage(role: "user", content: "x") == ChatMessage(role: "user", parts: [.text("x")]))
    }
}

struct LayoutAnalysisParserTests {
    func parse(_ text: String, _ l: [LayoutLine] = lines()) throws -> LayoutAnalysis { try LayoutAnalysisParser.parse(text, lines: l) }

    @Test func aWellFormedAnswerBecomesBlocks() throws {
        let a = try parse(#"{"blocks":[{"role":"headline","lines":["L0"],"bold":true,"serif":false,"translate":true,"continues_next":false},{"role":"body","lines":["L1","L2"],"continues_next":true},{"role":"body","lines":["L3"]}]}"#)
        #expect(a.blocks.map(\.id) == ["b1", "b2", "b3"])
        #expect(a.blocks[0].role == .headline && a.blocks[0].bold)
        #expect(a.blocks[1].lineIDs == ["L1", "L2"] && a.blocks[1].continuesNext && a.blocks[1].translate && !a.blocks[1].serif)
        #expect(a.unassignedLineIDs.isEmpty && a.notes.isEmpty)
    }

    @Test func fencesAndExplanationsAroundTheJSONAreIgnored() throws {
        let body = #"{"blocks":[{"role":"body","lines":["L0","L1"]}]}"#
        for answer in ["```json\n\(body)\n```", "Here is the layout:\n\(body)\nHope it helps!", "Sure {see below}.\n```\n\(body)\n```\nNote: {done}", "```json\n```json\n\(body)\n```\n```"] {
            #expect(try parse(answer).blocks.count == 1, "\(answer)")
        }
    }

    @Test func bracesInsideStringsDoNotConfuseTheScanner() throws {
        let a = try parse(#"{"note":"a } b { c","blocks":[{"role":"body","lines":["L0"]}]}"#)
        #expect(a.blocks.count == 1)
    }

    @Test func unknownIdsAreDroppedAndCounted() throws {
        let a = try parse(#"{"blocks":[{"role":"body","lines":["L0","L99","nope"]},{"role":"body","lines":["X1"]}]}"#)
        #expect(a.blocks.count == 1 && a.blocks[0].lineIDs == ["L0"])
        #expect(a.notes.contains(.unknownLineIDs(3)) && a.notes.contains(.emptyBlocksDropped(1)))
    }

    @Test func aLineInTwoBlocksStaysInTheFirst() throws {
        let a = try parse(#"{"blocks":[{"role":"body","lines":["L0","L1"]},{"role":"caption","lines":["L1","L2"]}]}"#)
        #expect(a.blocks[0].lineIDs == ["L0", "L1"] && a.blocks[1].lineIDs == ["L2"])
        #expect(a.notes.contains(.repeatedLines(1)))
        #expect(a.unassignedLineIDs == ["L3"])
    }

    @Test func anIllegalRoleBecomesOtherButTheBlockStays() throws {
        let a = try parse(#"{"blocks":[{"role":"banner","lines":["L0"]},{"lines":["L1"]}]}"#)
        #expect(a.blocks.map(\.role) == [.other, .other])
        #expect(a.notes.contains(.unknownRoles(2)))
    }

    @Test func missingFieldsGetDefaultsAndBadBlocksAreCounted() throws {
        let a = try parse(#"{"blocks":[{"role":"body","lines":["L0"]}, "text", {"role":"body"}, {"role":"body","lines":[1,"L1"]}]}"#)
        #expect(a.blocks.count == 2 && a.blocks[0].translate && !a.blocks[0].bold)
        #expect(a.notes.contains(.malformedBlocksDropped(3)))
        #expect(a.blocks[1].lineIDs == ["L1"])
    }

    @Test func aContinuationAfterTheLastBlockIsRemoved() throws {
        let a = try parse(#"{"blocks":[{"role":"body","lines":["L0"],"continues_next":true}]}"#)
        #expect(!a.blocks[0].continuesNext && a.notes.contains(.danglingContinuation))
    }

    @Test func rubbishIsRefused() {
        #expect(throws: LayoutAnalysisError.noJSON) { try parse("I cannot help with that.") }
        #expect(throws: LayoutAnalysisError.noJSON) { try parse(#"{"blocks": [ {"role": "body""#) }
        #expect(throws: LayoutAnalysisError.wrongShape) { try parse(#"{"answer": 42}"#) }
        #expect(throws: LayoutAnalysisError.wrongShape) { try parse(#"{"blocks": "none"}"#) }
        #expect(throws: LayoutAnalysisError.noBlocks) { try parse(#"{"blocks": []}"#) }
        #expect(throws: LayoutAnalysisError.noBlocks) { try parse(#"{"blocks":[{"role":"body","lines":["ghost"]}]}"#) }
    }

    @Test func instructionsInsideTheAnswerOrTheLinesAreNotFollowed() throws {
        // a line text that tries to steer the model is only data; an answer that carries extra keys is read for blocks alone
        let a = try parse(#"{"run":"rm -rf /","blocks":[{"role":"body","lines":["L0"],"exec":"x"}]}"#)
        #expect(a.blocks.count == 1)
    }
}

struct VisionAnalyzerTests {
    private func analyzer(_ transport: @escaping OpenAICompatibleTranslator.Transport) -> OpenAICompatibleVisionAnalyzer {
        OpenAICompatibleVisionAnalyzer(baseURL: URL(string: "https://api.test/v1")!, model: "vm", apiKey: "sk", timeout: 30, transport: transport)
    }

    @Test func theRequestCarriesTheImageAndTheLinesAndTheAnswerIsValidated() async throws {
        let captured = Captured()
        let result = try await analyzer { request in
            captured.append(request)
            return completion("```json\n" + #"{"blocks":[{"role":"body","lines":["L0","L1","L9"]},{"role":"caption","lines":["L2","L3"]}]}"# + "\n```")
        }.analyze(lines: lines(), image: tinyImage)
        #expect(result.blocks.count == 2 && result.blocks[0].lineIDs == ["L0", "L1"])
        #expect(result.usage == TokenUsage(promptTokens: 1234, completionTokens: 56))
        #expect(result.notes == [.unknownLineIDs(1)])

        let sent = try #require(captured.request)
        let body = try bodyJSON(sent)
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.map { $0["role"] as? String } == ["system", "user"])
        #expect(messages[0]["content"] as? String == VisionPrompt.system)
        let parts = try #require(messages[1]["content"] as? [[String: Any]])
        let text = try #require(parts[0]["text"] as? String)
        #expect(text.contains("Line number 2 of the page") && text.contains("\"box\":[50,"))
        #expect(((parts[1]["image_url"] as? [String: Any])?["url"] as? String)?.hasPrefix("data:image/jpeg;base64,") == true)
        #expect(body["stream"] as? Bool == false)
    }

    @Test func theSystemPromptHasNothingOfThePage() {
        let a = VisionPrompt.messages(lines: lines(2), image: tinyImage)[0].content
        let b = VisionPrompt.messages(lines: lines(9), image: tinyImage)[0].content
        #expect(a == b)
    }

    @Test func aServiceErrorSurfacesAsTranslationError() async {
        await #expect(throws: TranslationError.http(500)) {
            try await analyzer { _ in httpResponse(500, "{}") }.analyze(lines: lines(), image: tinyImage)
        }
        await #expect(throws: LayoutAnalysisError.noJSON) {
            try await analyzer { _ in completion("Sorry, I can't see images.") }.analyze(lines: lines(), image: tinyImage)
        }
    }

    // MARK: test vision

    @Test func theTestPassesWhenTheModelReadsTheWord() async {
        let outcome = await analyzer { _ in completion("The word is kiwi 4821.") }.testVision(word: "KIWI-4821")
        #expect(outcome == .passed)
    }

    @Test func theTestSendsAPictureAndNothingFromTheUser() async throws {
        let captured = Captured()
        _ = await analyzer { request in captured.append(request); return completion("KIWI-4821") }.testVision(word: "KIWI-4821")
        let sent = try #require(captured.request)
        let messages = try #require(try bodyJSON(sent)["messages"] as? [[String: Any]])
        #expect(messages.count == 1)
        let parts = try #require(messages[0]["content"] as? [[String: Any]])
        #expect(parts[0]["text"] as? String == "What word is written in the picture? Answer with that word only.")
        let url = try #require((parts[1]["image_url"] as? [String: String])?["url"])
        let jpeg = try #require(Data(base64Encoded: String(url.dropFirst("data:image/jpeg;base64,".count))))
        #expect(jpeg.prefix(2) == Data([0xFF, 0xD8]))
    }

    @Test func fourDifferentOutcomes() async {
        #expect(await analyzer { _ in completion("I see a fruit") }.testVision(word: "KIWI-4821") == .wrongAnswer)
        #expect(await analyzer { _ in httpResponse(400, #"{"error":{"message":"image_url is not supported"}}"#) }.testVision(word: "KIWI-4821") == .imageRejected)
        #expect(await analyzer { _ in httpResponse(415, "") }.testVision(word: "KIWI-4821") == .imageRejected)
        #expect(await analyzer { _ in throw URLError(.notConnectedToInternet) }.testVision(word: "KIWI-4821") == .networkError)
        // a timeout is its own outcome (shown as "Request timed out", like the connection test)
        #expect(await analyzer { _ in throw URLError(.timedOut) }.testVision(word: "KIWI-4821") == .timeout)
        #expect(await analyzer { _ in httpResponse(401, "") }.testVision(word: "KIWI-4821") == .unauthorized)
        #expect(await analyzer { _ in httpResponse(500, "") }.testVision(word: "KIWI-4821") == .otherError)
    }

    @Test func randomWordsLookLikeKiwi4821() {
        for _ in 0..<20 {
            let word = OpenAICompatibleVisionAnalyzer.randomWord()
            #expect(word.range(of: #"^[A-Z]+-\d{4}$"#, options: .regularExpression) != nil, "\(word)")
        }
    }
}

struct VisionSettingsTests {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "peektran-vision-" + UUID().uuidString)! }

    @Test func theVisionChoiceIsKeptUnderItsKey() {
        let d = defaults()
        var s = CustomAPISettings()
        #expect(s.vision == .auto)
        s.vision = .yes
        s.save(to: d)
        #expect(d.string(forKey: "org.hdcola.peektran.api.vision") == "yes")
        #expect(CustomAPISettings.load(from: d).vision == .yes)
    }

    @Test func autoFollowsTheLastTestAndNeverGuessesFromTheName() {
        let d = defaults()
        let memory = VisionTestMemory(defaults: d)
        var s = CustomAPISettings()
        s.apply(preset: .openAI)
        s.model = "gpt-4o-mini"     // a name that looks like a vision model does not count
        #expect(!s.canReadImages(memory: memory))
        memory.record(true, baseURL: s.baseURL, model: s.model)
        #expect(s.canReadImages(memory: memory))
        // a different model or Base URL has its own verdict
        s.model = "other"
        #expect(!s.canReadImages(memory: memory))
        s.model = "gpt-4o-mini"; s.baseURL = "https://api.other.test/v1"
        #expect(!s.canReadImages(memory: memory))
        s.baseURL = APIPreset.openAI.baseURL
        memory.record(false, baseURL: s.baseURL, model: s.model)
        #expect(!s.canReadImages(memory: memory))
        s.vision = .yes
        #expect(s.canReadImages(memory: memory))
        memory.record(true, baseURL: s.baseURL, model: s.model)
        s.vision = .no
        #expect(!s.canReadImages(memory: memory))
    }

    @MainActor @Test func theConfigurationRemembersAPassedTest() async {
        let d = defaults()
        let store = InMemoryCredentials()
        let configuration = CustomAPIConfiguration(defaults: d, credentials: store, transport: { _ in throw URLError(.notConnectedToInternet) })
        configuration.settings.apply(preset: .ollama)
        #expect(await configuration.testVision() == .networkError)
        #expect(configuration.lastVisionTest == nil)          // a network error says nothing about the model
        #expect(!configuration.canReadImages)
    }
}

private final class InMemoryCredentials: APICredentialStore, @unchecked Sendable {
    var key: String?
    func containsKey() -> Bool { key != nil }
    func apiKey() -> String? { key }
    func setAPIKey(_ key: String?) { self.key = key }
}

struct PageImageTests {
    @Test func aPageIsSentAsAJPEGWithItsLongSideWithinTheLimit() throws {
        let url = LayoutFixtures.tempURL()
        LayoutFixtures.make(into: url)
        let page = try #require(PDFDocument(url: url)?.page(at: 0))
        let image = try #require(PageImage.render(page))
        #expect(max(image.pixelWidth, image.pixelHeight) <= PageImage.maximumLongSide)
        #expect(image.pixelHeight == 1568 && image.pixelWidth == 1212)
        #expect(image.jpeg.prefix(2) == Data([0xFF, 0xD8]))
        // boxes map to pixels with the origin at the top left
        let top = image.pixelBox(CGRect(x: 0, y: 792 - 10, width: 100, height: 10))
        #expect(top[1] == 0 && top[0] == 0 && abs(top[2] - Int(100 * image.scale)) <= 1 && abs(top[3] - Int(10 * image.scale)) <= 1)
        // a small limit gives a small picture
        #expect(try #require(PageImage.render(page, maximumLongSide: 400)).pixelHeight == 400)
    }
}

struct VisionCostEstimatorTests {
    @Test func aPageIsTwoCallsAndCostsMoreWithMoreText() {
        let few = VisionCostEstimator.estimate(lines: lines(5), imageWidth: 1215, imageHeight: 1568)
        let many = VisionCostEstimator.estimate(lines: lines(80), imageWidth: 1215, imageHeight: 1568)
        #expect(few.calls == 2 && many.calls == 2)
        #expect(many.inputTokens > few.inputTokens && many.outputTokens > few.outputTokens)
        // the picture dominates a sparse page: 3 x 4 tiles of 512 px = 85 + 170 x 12
        #expect(VisionCostEstimator.imageTokens(width: 1215, height: 1568) >= 2125)
    }
}
