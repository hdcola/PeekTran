import CoreGraphics
import CoreText
import Foundation

/// Chinese text set with CoreText: one text flowing through a chain of rectangles.
enum LayoutTypesetter {
    static let sansRegular = "PingFangSC-Regular", sansBold = "PingFangSC-Semibold"
    static let serifRegular = "STSongti-SC-Regular", serifBold = "STSongti-SC-Bold"
    /// Line heights tried from loose to tight, as multiples of the font size.
    static let lineHeightSteps: [CGFloat] = [1.3, 1.2, 1.12]

    static func fontName(serif: Bool, bold: Bool) -> String {
        serif ? (bold ? serifBold : serifRegular) : (bold ? sansBold : sansRegular)
    }

    static func attributed(_ text: String, style: LayoutTextStyle) -> NSAttributedString {
        let colorKey = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
        let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)
        let font = CTFontCreateWithName(fontName(serif: style.serif, bold: style.bold) as CFString, style.size, nil)
        let out = NSMutableAttributedString(string: text, attributes: [fontKey: font, colorKey: style.color.cgColor])
        if let mark = style.trailingMark {
            let markFont = CTFontCreateWithName(sansRegular as CFString, style.size * 0.8, nil)
            out.append(NSAttributedString(string: " " + mark, attributes: [
                fontKey: markFont, colorKey: (style.trailingMarkColor ?? style.color).cgColor,
            ]))
        }
        var height = style.lineHeight
        let paragraph = withUnsafePointer(to: &height) { pointer -> CTParagraphStyle in
            var settings = [
                CTParagraphStyleSetting(spec: .minimumLineHeight, valueSize: MemoryLayout<CGFloat>.size, value: pointer),
                CTParagraphStyleSetting(spec: .maximumLineHeight, valueSize: MemoryLayout<CGFloat>.size, value: pointer),
            ]
            return CTParagraphStyleCreate(&settings, 2)
        }
        out.addAttribute(NSAttributedString.Key(kCTParagraphStyleAttributeName as String), value: paragraph,
                         range: NSRange(location: 0, length: out.length))
        return out
    }

    /// The path CoreText lays a frame in: the box of the original lines, plus room below for the descent
    /// (the text is measured against `rect.height + slack`).
    static func path(for rect: CGRect, size: CGFloat) -> CGPath {
        let slack = slackBelow(size: size)
        return CGPath(rect: CGRect(x: rect.minX, y: rect.minY - slack, width: rect.width, height: rect.height + slack), transform: nil)
    }

    static func slackBelow(size: CGFloat) -> CGFloat { 0.3 * size }

    struct Layout {
        var frames: [CTFrame]
        /// Whether all of the text is in the frames.
        var complete: Bool
        var lineCounts: [Int]
    }

    /// Flows the text through `rects` in order.
    static func layout(_ text: NSAttributedString, in rects: [CGRect], size: CGFloat) -> Layout {
        let setter = CTFramesetterCreateWithAttributedString(text)
        var location = 0
        var frames: [CTFrame] = [], counts: [Int] = []
        for rect in rects {
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: location, length: 0), path(for: rect, size: size), nil)
            let visible = CTFrameGetVisibleStringRange(frame)
            frames.append(frame)
            counts.append((CTFrameGetLines(frame) as? [CTLine])?.count ?? 0)
            location += visible.length
            if location >= text.length { break }
        }
        return Layout(frames: frames, complete: location >= text.length, lineCounts: counts)
    }

    struct Fit {
        var style: LayoutTextStyle
        var usedHeights: [CGFloat]
    }

    /// The largest size from `start` down to `floor` (in steps of a quarter point, tightening the line
    /// height before shrinking) at which the whole text fits the frames; nil if none does.
    static let loosestLineHeight: CGFloat = 1.6

    /// With `spread`, a text that fits at the original size with room to spare (Chinese is shorter than English) gets more space
    /// between its lines, up to 1.6 times the size, so the paragraph fills about the space the English had instead of leaving a gap
    /// under it. A text that had to be made smaller is left as tight as it was.
    static func fit(text: String, rects: [CGRect], base: LayoutTextStyle, start: CGFloat, floor: CGFloat, spread: Bool = false) -> Fit? {
        guard var fit = fit(text: text, rects: rects, base: base, start: start, floor: floor) else { return nil }
        guard spread, abs(fit.style.size - start) < 0.0001 else { return fit }
        var step = fit.style.lineHeight / fit.style.size
        while step + 0.05 <= loosestLineHeight + 0.0001 {
            step += 0.05
            var style = fit.style
            style.lineHeight = style.size * step
            let loose = layout(attributed(text, style: style), in: rects, size: style.size)
            guard loose.complete else { break }
            fit = Fit(style: style, usedHeights: loose.lineCounts.map { CGFloat($0) * style.lineHeight })
        }
        return fit
    }

    static func fit(text: String, rects: [CGRect], base: LayoutTextStyle, start: CGFloat, floor: CGFloat) -> Fit? {
        var size = start
        while size >= floor - 0.0001 {
            for step in lineHeightSteps {
                var style = base
                style.size = size
                style.lineHeight = size * step
                let layout = layout(attributed(text, style: style), in: rects, size: size)
                if layout.complete {
                    return Fit(style: style, usedHeights: layout.lineCounts.map { CGFloat($0) * style.lineHeight })
                }
            }
            size -= 0.25
        }
        return nil
    }

    static func draw(text: String, style: LayoutTextStyle, rects: [CGRect], in context: CGContext) {
        let layout = layout(attributed(text, style: style), in: rects, size: style.size)
        for frame in layout.frames { CTFrameDraw(frame, context) }
    }
}
