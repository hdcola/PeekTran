import CoreGraphics

/// Size arithmetic for the screenshot-OCR retries, kept out of the AppKit
/// shell so it can be unit-tested.
public enum OCRImageGeometry {
    /// How much to enlarge a crop before a retry read: thin selections need
    /// far more than 2x (14 px of height is still unreadable at 28 px), so the
    /// factor aims for a height of about `targetHeight`, never below 2x, never
    /// above `maxFactor`, and never so large the width passes `maxSide`.
    public static func upscaleFactor(
        width: Int, height: Int, targetHeight: Int = 96, maxFactor: Int = 8, maxSide: Int = 8_000
    ) -> Int {
        guard width > 0, height > 0 else { return 2 }
        let forHeight = (targetHeight + height - 1) / height
        let widthLimit = max(2, maxSide / width)
        return max(2, min(forHeight, maxFactor, widthLimit))
    }

    /// Where the health-check text goes. The canvas is never shorter than the
    /// stamp, so a 14 px-high crop is extended downward rather than having the
    /// stamp clipped away; `box` is in bottom-left-origin canvas coordinates.
    public struct CanaryLayout: Equatable, Sendable {
        public let canvasHeight: Int
        public let fontSize: CGFloat
        public let box: CGRect
    }

    public static func canaryLayout(width: Int, height: Int) -> CanaryLayout {
        let fontSize = max(24, min(CGFloat(height) / 6, 64))
        let boxHeight = (fontSize * 1.6).rounded(.up)
        let canvasHeight = max(height, Int(boxHeight))
        let box = CGRect(x: 0, y: 0, width: min(CGFloat(width), fontSize * 14), height: boxHeight)
        return CanaryLayout(canvasHeight: canvasHeight, fontSize: fontSize, box: box)
    }
}
