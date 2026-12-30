import AppKit
import CoreGraphics
import Vision
import XCTest
@testable import PeekTranCore

final class OCRImageGeometryTests: XCTestCase {
    func testCanaryAlwaysFitsInsideItsCanvas() {
        for height in [1, 6, 14, 30, 60, 120, 400, 2000] {
            for width in [20, 410, 1260] {
                let layout = OCRImageGeometry.canaryLayout(width: width, height: height)
                XCTAssertGreaterThanOrEqual(layout.canvasHeight, height)
                XCTAssertLessThanOrEqual(layout.box.maxY, CGFloat(layout.canvasHeight), "\(width)x\(height)")
                XCTAssertLessThanOrEqual(layout.box.maxX, CGFloat(width))
            }
        }
    }

    func testTallImagesKeepTheirHeight() {
        XCTAssertEqual(OCRImageGeometry.canaryLayout(width: 1260, height: 600).canvasHeight, 600)
    }

    func testUpscaleGrowsAsTheSelectionGetsThinner() {
        let thin = OCRImageGeometry.upscaleFactor(width: 410, height: 14)
        let medium = OCRImageGeometry.upscaleFactor(width: 410, height: 60)
        XCTAssertGreaterThanOrEqual(14 * thin, 96)
        XCTAssertGreaterThan(thin, 2)
        XCTAssertGreaterThanOrEqual(medium, 2)
        XCTAssertLessThanOrEqual(medium, thin)
        XCTAssertEqual(OCRImageGeometry.upscaleFactor(width: 800, height: 900), 2)
    }

    func testUpscaleIsBounded() {
        XCTAssertLessThanOrEqual(OCRImageGeometry.upscaleFactor(width: 100, height: 1), 8)
        XCTAssertLessThanOrEqual(5_000 * OCRImageGeometry.upscaleFactor(width: 5_000, height: 10), 8_000 * 2)
        XCTAssertEqual(OCRImageGeometry.upscaleFactor(width: 0, height: 0), 2)
    }

    /// The stamp laid out for a 14 px-high crop is still readable by Vision.
    func testVisionReadsCanaryOnFourteenPixelCrop() async throws {
        for (width, height) in [(410, 14), (410, 60)] {
            let layout = OCRImageGeometry.canaryLayout(width: width, height: height)
            let context = try XCTUnwrap(CGContext(
                data: nil, width: width, height: layout.canvasHeight, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: layout.canvasHeight))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            ("PeekTran text check" as NSString).draw(
                at: CGPoint(x: 8, y: layout.fontSize * 0.3),
                withAttributes: [.font: NSFont.systemFont(ofSize: layout.fontSize * 0.8), .foregroundColor: NSColor.black])
            NSGraphicsContext.restoreGraphicsState()
            let image = try XCTUnwrap(context.makeImage())
            var request = RecognizeTextRequest()
            request.recognitionLevel = .accurate
            let lines: [RecognizedTextObservation]
            do { lines = try await request.perform(on: image) } catch { throw XCTSkip("Vision unavailable here: \(error)") }
            XCTAssertTrue(lines.contains { $0.topCandidates(1).first?.string.localizedCaseInsensitiveContains("Peek") == true }, "\(width)x\(height)")
        }
    }
}
