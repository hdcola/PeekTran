import CoreGraphics
import Foundation

/// A page drawn to pixels, to read the colour around text from. Rows are stored top down.
struct PixelRaster {
    let width: Int, height: Int
    /// Pixels per point.
    let scale: CGFloat
    /// The crop box of the page this shows.
    let box: CGRect
    private let data: [UInt8]

    init(width: Int, height: Int, scale: CGFloat, box: CGRect, data: [UInt8]) {
        self.width = width; self.height = height; self.scale = scale; self.box = box; self.data = data
    }

    /// `draw` paints the page into a context already set up so that page points map to pixels.
    init?(box: CGRect, scale: CGFloat, draw: (CGContext) -> Void) {
        let w = max(1, Int((box.width * scale).rounded(.up))), h = max(1, Int((box.height * scale).rounded(.up)))
        var buffer = [UInt8](repeating: 0, count: w * h * 4)
        let ok: Bool = buffer.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: w, height: h))
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -box.minX, y: -box.minY)
            draw(context)
            return true
        }
        guard ok else { return nil }
        self.init(width: w, height: h, scale: scale, box: box, data: buffer)
    }

    /// The colour at a point of the page (PDF coordinates).
    func pixel(atX x: CGFloat, y: CGFloat) -> (UInt8, UInt8, UInt8) {
        let ix = min(max(Int(((x - box.minX) * scale).rounded(.down)), 0), width - 1)
        let iy = min(max(height - 1 - Int(((y - box.minY) * scale).rounded(.down)), 0), height - 1)
        let o = (iy * width + ix) * 4
        return (data[o], data[o + 1], data[o + 2])
    }

    struct Background {
        var color: LayoutColor
        /// The share of the sampled ring within `tolerance` of the colour. 1 is a flat colour.
        var dominance: Double
        /// The average of that share: the better paint when the colour is not flat.
        var mean: LayoutColor
    }

    /// The colour just outside `rect`: the most common exact colour of a ring of pixels around it, and how
    /// much of the ring is that colour (within `tolerance` levels per channel). An exact mode, not a
    /// bucketed median: a bucket's median came out slightly lighter than the grey it stood for.
    ///
    /// `ignoring` are other lines of text: with tight leading the ring runs through their letters, which say nothing
    /// about the background. (When that leaves almost none of the ring, all of it counts.)
    func background(around rect: CGRect, margin: CGFloat = 1.2, tolerance: Int = 3, ignoring others: [CGRect] = []) -> Background {
        var samples: [(UInt8, UInt8, UInt8)] = []
        var clear: [(UInt8, UInt8, UInt8)] = []
        let step = 1 / scale
        let neighbours = others.filter { $0.intersects(rect.insetBy(dx: -margin - 1, dy: -margin - 1)) }
        func sample(_ x: CGFloat, _ y: CGFloat) {
            let value = pixel(atX: x, y: y)
            samples.append(value)
            if !neighbours.contains(where: { $0.contains(CGPoint(x: x, y: y)) }) { clear.append(value) }
        }
        var x = rect.minX
        while x <= rect.maxX {
            sample(x, rect.minY - margin); sample(x, rect.maxY + margin)
            x += step
        }
        var y = rect.minY
        while y <= rect.maxY {
            sample(rect.minX - margin, y); sample(rect.maxX + margin, y)
            y += step
        }
        if clear.count * 4 >= samples.count { samples = clear }
        guard !samples.isEmpty else {
            return Background(color: LayoutColor(red: 1, green: 1, blue: 1), dominance: 0, mean: LayoutColor(red: 1, green: 1, blue: 1))
        }
        var counts: [UInt32: Int] = [:]
        for s in samples { counts[UInt32(s.0) << 16 | UInt32(s.1) << 8 | UInt32(s.2), default: 0] += 1 }
        let mode = counts.max { $0.value < $1.value }!.key
        let (mr, mg, mb) = (Int(mode >> 16), Int(mode >> 8 & 0xFF), Int(mode & 0xFF))
        let near = samples.filter { abs(Int($0.0) - mr) <= tolerance && abs(Int($0.1) - mg) <= tolerance && abs(Int($0.2) - mb) <= tolerance }
        func average(_ channel: ((UInt8, UInt8, UInt8)) -> UInt8) -> Double {
            Double(near.reduce(0) { $0 + Int(channel($1)) }) / Double(max(1, near.count)) / 255
        }
        return Background(color: LayoutColor(red: Double(mr) / 255, green: Double(mg) / 255, blue: Double(mb) / 255),
                          dominance: Double(near.count) / Double(samples.count),
                          mean: LayoutColor(red: average { $0.0 }, green: average { $0.1 }, blue: average { $0.2 }))
    }

    /// The colour to paint over `rect` with, or nil when what is around it is not plain enough to be painted over.
    /// A flat colour first; then a textured or faintly graded one (paper grain, a tinted panel, a dark sky), read close
    /// to the text so that the edge of its panel is not in the ring: most of it within `texturedTolerance` of one colour.
    func coverColor(around rect: CGRect, ignoring others: [CGRect]) -> LayoutColor? {
        let flat = background(around: rect, ignoring: others)
        if flat.dominance >= Self.flatShare { return flat.color }
        let textured = background(around: rect, margin: Self.texturedMargin, tolerance: Self.texturedTolerance, ignoring: others)
        return textured.dominance >= Self.texturedShare ? textured.mean : nil
    }

    static let flatShare = 0.7
    static let texturedShare = 0.85
    static let texturedTolerance = 22
    static let texturedMargin: CGFloat = 0.2
}
