import Foundation

/// A rough forecast of what one page costs in the layout translation: two calls (analysis, translation).
/// Services count image tokens differently, so the picture is priced by the larger of two common rules (512-pixel tiles
/// at 85 + 170 each, and width x height / 750). The real numbers come from `usage` in the answers; the estimate only
/// has to show the right order of magnitude before the job starts.
public struct PageCostEstimate: Equatable, Sendable {
    public var calls: Int
    public var inputTokens: Int
    public var outputTokens: Int
    public var totalTokens: Int { inputTokens + outputTokens }
}

public enum VisionCostEstimator {
    static let analysisPromptTokens = 450
    static let translationPromptTokens = 200

    public static func imageTokens(width: Int, height: Int) -> Int {
        let tiles = ((width + 511) / 512) * ((height + 511) / 512)
        return max(85 + 170 * tiles, width * height / 750)
    }

    /// Characters to tokens: about 3 per token for Latin text.
    static func textTokens(_ characters: Int) -> Int { (characters + 2) / 3 }

    public static func estimate(lines: [LayoutLine], imageWidth: Int, imageHeight: Int) -> PageCostEstimate {
        let characters = lines.reduce(0) { $0 + min($1.text.count, 300) }
        let text = textTokens(characters)
        let analysisIn = analysisPromptTokens + imageTokens(width: imageWidth, height: imageHeight) + text + lines.count * 25
        let analysisOut = max(1, lines.count / 3) * 40
        let translationIn = translationPromptTokens + text + lines.count * 8
        let translationOut = Int(Double(text) * 1.2)
        return PageCostEstimate(calls: 2, inputTokens: analysisIn + translationIn, outputTokens: analysisOut + translationOut)
    }

    public static func estimate(lines: [LayoutLine], image: PageImage) -> PageCostEstimate {
        estimate(lines: lines, imageWidth: image.pixelWidth, imageHeight: image.pixelHeight)
    }
}
