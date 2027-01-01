import AppKit
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// A page as the vision model sees it: a JPEG whose long side is at most `maximumLongSide` pixels.
public struct PageImage: Equatable, Sendable {
    public static let maximumLongSide = 1568
    public static let jpegQuality: CGFloat = 0.85

    public var jpeg: Data
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// Pixels per PDF point.
    public var scale: CGFloat
    /// The crop box of the page (PDF points).
    public var box: CGRect

    public init(jpeg: Data, pixelWidth: Int, pixelHeight: Int, scale: CGFloat, box: CGRect) {
        self.jpeg = jpeg; self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight; self.scale = scale; self.box = box
    }

    /// A box in PDF coordinates as pixels of this image (origin top left): x0, y0, x1, y1.
    public func pixelBox(_ rect: CGRect) -> [Int] {
        let x0 = (rect.minX - box.minX) * scale, x1 = (rect.maxX - box.minX) * scale
        let y0 = (box.maxY - rect.maxY) * scale, y1 = (box.maxY - rect.minY) * scale
        func clamp(_ v: CGFloat, _ upper: Int) -> Int { min(max(Int(v.rounded()), 0), upper) }
        return [clamp(x0, pixelWidth), clamp(y0, pixelHeight), clamp(x1, pixelWidth), clamp(y1, pixelHeight)]
    }

    /// Draws the page (without link borders or other annotations, as the layout output has none) and encodes it.
    public static func render(_ page: PDFPage, maximumLongSide: Int = PageImage.maximumLongSide, quality: CGFloat = PageImage.jpegQuality) -> PageImage? {
        let box = page.bounds(for: .cropBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let scale = CGFloat(maximumLongSide) / max(box.width, box.height)
        let width = max(1, Int((box.width * scale).rounded())), height = max(1, Int((box.height * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: CGFloat(width) / box.width, y: CGFloat(height) / box.height)
        context.translateBy(x: -box.minX, y: -box.minY)
        let display = page.displaysAnnotations
        page.displaysAnnotations = false
        page.draw(with: .cropBox, to: context)
        page.displaysAnnotations = display
        guard let image = context.makeImage(), let jpeg = jpegData(image, quality: quality) else { return nil }
        return PageImage(jpeg: jpeg, pixelWidth: width, pixelHeight: height, scale: CGFloat(width) / box.width, box: box)
    }

    static func jpegData(_ image: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
