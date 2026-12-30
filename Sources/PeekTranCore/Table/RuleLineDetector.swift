import Foundation

/// Counts the long horizontal and vertical lines in a grayscale picture of a
/// table, to tell a ruled table from words that merely line up.
public enum RuleLineDetector {
    public struct Result: Equatable, Sendable {
        public let horizontal: Int
        public let vertical: Int

        public init(horizontal: Int, vertical: Int) {
            self.horizontal = horizontal
            self.vertical = vertical
        }

        /// A ruled table has at least two lines each way (a frame alone is
        /// two each way; header-underline-only layouts do not count).
        public var hasRuleLines: Bool { horizontal >= 2 && vertical >= 2 }
    }

    /// A line is dark or light against the picture's median luminance by at
    /// least this much (0–255).
    static let contrast = 60
    /// ... and runs across at least this share of the picture.
    static let minimumShare = 0.5
    /// Gaps up to this many pixels do not break a run (anti-aliasing, dashes).
    static let gapTolerance = 2

    /// - Parameter luminance: `width * height` bytes, row-major, top row first.
    public static func detect(luminance: [UInt8], width: Int, height: Int) -> Result {
        guard width > 0, height > 0, luminance.count >= width * height else { return Result(horizontal: 0, vertical: 0) }
        let background = Int(luminance.sorted()[luminance.count / 2])
        func isInk(_ x: Int, _ y: Int) -> Bool { abs(Int(luminance[y * width + x]) - background) >= contrast }

        func longestRun(count: Int, ink: (Int) -> Bool) -> Int {
            var best = 0, run = 0, gap = 0
            for i in 0..<count {
                if ink(i) {
                    run += gap + 1
                    gap = 0
                } else if run > 0 {
                    gap += 1
                    if gap > gapTolerance { best = max(best, run); run = 0; gap = 0 }
                }
            }
            return max(best, run)
        }
        /// Adjacent qualifying scan lines are one drawn line.
        func groups(_ qualifying: [Bool]) -> Int {
            var count = 0, previous = false
            for flag in qualifying {
                if flag, !previous { count += 1 }
                previous = flag
            }
            return count
        }
        let horizontal = (0..<height).map { y in
            Double(longestRun(count: width) { isInk($0, y) }) >= Double(width) * minimumShare
        }
        let vertical = (0..<width).map { x in
            Double(longestRun(count: height) { isInk(x, $0) }) >= Double(height) * minimumShare
        }
        return Result(horizontal: groups(horizontal), vertical: groups(vertical))
    }
}
