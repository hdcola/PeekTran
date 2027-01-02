import AppKit
import CoreText
import Foundation

/// The page analysis through an OpenAI-compatible `chat/completions` service that reads images (the same Base URL,
/// model, key and timeout as the translation backend). One call per page.
public struct OpenAICompatibleVisionAnalyzer: PageLayoutAnalyzer {
    private let client: OpenAICompatibleTranslator

    public init(client: OpenAICompatibleTranslator) { self.client = client }

    public init(baseURL: URL, model: String, apiKey: String?, timeout: TimeInterval,
                transport: @escaping OpenAICompatibleTranslator.Transport = OpenAICompatibleTranslator.urlSessionTransport) {
        client = OpenAICompatibleTranslator(baseURL: baseURL, model: model, apiKey: apiKey, timeout: timeout,
                                            transport: transport, streamTransport: nil)
    }

    public func analyze(lines: [LayoutLine], image: PageImage) async throws -> LayoutAnalysis {
        let messages = VisionPrompt.messages(lines: lines, image: image)
        let completion = try await client.chat(messages: messages, maxTokens: min(lines.count * 60 + 512, 8192))
        var analysis = try LayoutAnalysisParser.parse(completion.text, lines: lines)
        analysis.usage = completion.usage
        return analysis
    }

    // MARK: - "Test vision"

    public enum TestOutcome: Equatable, Sendable {
        /// The model read the word on the picture.
        case passed
        /// The service answered but not with the word: the model does not look at pictures, or cannot read them.
        case wrongAnswer
        /// The service refused the request that carries a picture (400, 415 or 422).
        case imageRejected
        case unauthorized
        /// The request timed out (shown with the same wording as the connection test).
        case timeout
        case networkError
        case otherError
        /// The saved key could not be read; no request was made.
        case keyUnavailable
    }

    /// A small generated picture with a random word (`KIWI-4821`); the model must say what is written on it. The
    /// picture holds nothing of the user's. `word` is injectable for tests.
    public func testVision(word: String = OpenAICompatibleVisionAnalyzer.randomWord()) async -> TestOutcome {
        guard let jpeg = Self.testImage(word) else { return .otherError }
        let message = ChatMessage.user(text: "What word is written in the picture? Answer with that word only.", jpeg: jpeg)
        do {
            let completion = try await client.chat(messages: [message], maxTokens: 64, requireCompleteAnswer: false)
            return Self.normalised(completion.text).contains(Self.normalised(word)) ? .passed : .wrongAnswer
        } catch let error as TranslationError {
            switch error {
            case .http(400), .http(415), .http(422): return .imageRejected
            case .unauthorized: return .unauthorized
            case .keyAccessDenied: return .keyUnavailable
            case .timeout: return .timeout
            case .network, .nodeUnreachable, .insecureEndpoint: return .networkError
            default: return .otherError
            }
        } catch {
            return .networkError
        }
    }

    public static func randomWord() -> String {
        let words = ["KIWI", "MANGO", "LEMON", "OLIVE", "PEACH", "BERRY", "MELON", "GRAPE"]
        return "\(words.randomElement()!)-\(Int.random(in: 1000...9999))"
    }

    private static func normalised(_ text: String) -> String {
        text.uppercased().filter { $0.isLetter || $0.isNumber }
    }

    static func testImage(_ word: String) -> Data? {
        let (width, height) = (480, 160)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 72, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: word, attributes: [
            .font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
        ]))
        let bounds = CTLineGetBoundsWithOptions(line, [])
        context.textPosition = CGPoint(x: (CGFloat(width) - bounds.width) / 2 - bounds.minX, y: (CGFloat(height) - bounds.height) / 2 - bounds.minY)
        CTLineDraw(line, context)
        guard let image = context.makeImage() else { return nil }
        return PageImage.jpegData(image, quality: 0.9)
    }
}
