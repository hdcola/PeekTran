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
    }

    /// The colour just outside `rect`: the most common exact colour of a ring of pixels around it, and how
    /// much of the ring is that colour (within `tolerance` levels per channel). An exact mode, not a
    /// bucketed median: a bucket's median came out slightly lighter than the grey it stood for.
    func background(around rect: CGRect, margin: CGFloat = 1.2, tolerance: Int = 3) -> Background {
        var samples: [(UInt8, UInt8, UInt8)] = []
        let step = 1 / scale
        var x = rect.minX
        while x <= rect.maxX {
            samples.append(pixel(atX: x, y: rect.minY - margin)); samples.append(pixel(atX: x, y: rect.maxY + margin))
            x += step
        }
        var y = rect.minY
        while y <= rect.maxY {
            samples.append(pixel(atX: rect.minX - margin, y: y)); samples.append(pixel(atX: rect.maxX + margin, y: y))
            y += step
        }
        guard !samples.isEmpty else { return Background(color: LayoutColor(red: 1, green: 1, blue: 1), dominance: 0) }
        var counts: [UInt32: Int] = [:]
        for s in samples { counts[UInt32(s.0) << 16 | UInt32(s.1) << 8 | UInt32(s.2), default: 0] += 1 }
        let mode = counts.max { $0.value < $1.value }!.key
        let (mr, mg, mb) = (Int(mode >> 16), Int(mode >> 8 & 0xFF), Int(mode & 0xFF))
        let near = samples.filter { abs(Int($0.0) - mr) <= tolerance && abs(Int($0.1) - mg) <= tolerance && abs(Int($0.2) - mb) <= tolerance }.count
        return Background(color: LayoutColor(red: Double(mr) / 255, green: Double(mg) / 255, blue: Double(mb) / 255),
                          dominance: Double(near) / Double(samples.count))
    }
}
