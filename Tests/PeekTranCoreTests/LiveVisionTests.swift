import Foundation
import PDFKit
import Testing
@testable import PeekTranCore

// "Test vision" and the page analysis against a real OpenAI-compatible vision endpoint.
// Skipped unless the environment names one, so `swift test` stays offline. Only the generated test picture
// and the generated fixture page (LayoutFixtures) are sent, never a user's document. Nothing about the
// endpoint or key is written to the repository or printed.
//
//   PEEKTRAN_LIVE_VISION_BASE_URL=http://localhost:1234/v1 \
//   PEEKTRAN_LIVE_VISION_MODEL=lfm3-vl-2b \
//   PEEKTRAN_LIVE_VISION_KEY=...           (optional for a local server)
//   swift test --filter LiveVisionTests

private enum LiveVision {
    static let env = ProcessInfo.processInfo.environment
    static var baseURL: URL? { env["PEEKTRAN_LIVE_VISION_BASE_URL"].flatMap { URL(string: $0) } }
    static var model: String? { env["PEEKTRAN_LIVE_VISION_MODEL"] }
    static var configured: Bool { baseURL != nil && !(model ?? "").isEmpty }
    static func analyzer() -> OpenAICompatibleVisionAnalyzer {
        OpenAICompatibleVisionAnalyzer(baseURL: baseURL!, model: model!, apiKey: env["PEEKTRAN_LIVE_VISION_KEY"], timeout: 180)
    }
}

@Suite(.enabled(if: LiveVision.configured, "set PEEKTRAN_LIVE_VISION_BASE_URL and PEEKTRAN_LIVE_VISION_MODEL"))
struct LiveVisionTests {
    @Test func theModelReadsTheTestPicture() async {
        var outcomes: [OpenAICompatibleVisionAnalyzer.TestOutcome] = []
        for _ in 0..<3 { outcomes.append(await LiveVision.analyzer().testVision()) }
        print("LIVE test vision x3:", outcomes)
        #expect(outcomes.contains(.passed))
    }

    @Test func theFixturePageIsAnalysed() async throws {
        let (url, lines) = LayoutFixtures.makeSource()
        let page = try #require(PDFDocument(url: url)?.page(at: 0))
        let image = try #require(PageImage.render(page))
        let estimate = VisionCostEstimator.estimate(lines: lines, image: image)
        let started = Date()
        do {
            let analysis = try await LiveVision.analyzer().analyze(lines: lines, image: image)
            print("LIVE analysis: \(lines.count) lines -> \(analysis.blocks.count) blocks, unassigned \(analysis.unassignedLineIDs.count), notes \(analysis.notes), roles \(analysis.blocks.map(\.role.rawValue)), usage \(String(describing: analysis.usage)), estimate in/out \(estimate.inputTokens)/\(estimate.outputTokens), \(Int(Date().timeIntervalSince(started))) s")
            #expect(!analysis.blocks.isEmpty)
        } catch {
            // the generated fixture page only: the raw answer helps to see how a model goes wrong
            if let raw = try? await OpenAICompatibleTranslator(baseURL: LiveVision.baseURL!, model: LiveVision.model!, apiKey: LiveVision.env["PEEKTRAN_LIVE_VISION_KEY"], timeout: 180, streamTransport: nil)
                .chat(messages: VisionPrompt.messages(lines: lines, image: image), maxTokens: 2048) {
                print("LIVE raw answer (\(raw.text.count) chars):", raw.text.prefix(600).replacingOccurrences(of: "\n", with: " "))
            }
            print("LIVE analysis failed with \(error) after \(Int(Date().timeIntervalSince(started))) s")
            Issue.record("analysis failed: \(error)")
        }
    }
}
