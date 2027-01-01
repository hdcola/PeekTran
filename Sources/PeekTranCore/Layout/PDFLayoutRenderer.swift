import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

public struct LayoutRenderOptions: Sendable {
    /// Translated pages are drawn to a picture (with the covers on it) and only the Chinese is real text, so the
    /// English is gone from the text layer. False keeps the page as vector graphics, English text layer included.
    public var rasterize = true
    public var dpi: CGFloat = 200
    public var jpegQuality: CGFloat = 0.8
    /// Decides whether a font may be carried by the output. A font that may not is not embedded: the
    /// pages are then pictures with no text layer at all.
    public var fontPermission: @Sendable (String) -> FontEmbeddingPolicy.Permission = { FontEmbeddingPolicy.permission(forFontNamed: $0) }

    /// When the self-check finds problems, the blocks at fault stay English and the check runs again on the rest, up to this many
    /// times, before the whole page is given up. 0: any problem keeps the whole page as it was.
    public var selfCheckRepairRounds = 3

    /// Copy the source's links and other annotations onto the output (links without a border; markup on translated words is dropped).
    public var keepAnnotations = true

    public init() {}
}

public struct LayoutRenderResult: Sendable {
    public var data: Data
    public var pages: [LayoutPageResult]
    /// True when a font's embedding flag forbade carrying it, so translated pages have no text layer.
    public var textLayerOmitted: Bool
}

public enum LayoutRenderError: Error, Equatable {
    case cannotOpenSource
    case noPages
    case cannotCreateOutput
}

/// Writes the output PDF: each requested page is the source page with the English painted over and the
/// translation set on it, or, when the page cannot be translated safely, the source page as it was.
/// Only system frameworks are used (PDFKit, Core Graphics, Core Text, ImageIO).
public enum PDFLayoutRenderer {
    /// PDFKit is not for concurrent use: one render at a time, whoever asks (the job's last step, a page preview).
    private static let renderLock = NSLock()

    /// Pages of the output, in the order given. A page with no blocks is copied.
    public static func render(source: URL, pages: [LayoutPageInput], options: LayoutRenderOptions = LayoutRenderOptions()) throws -> LayoutRenderResult {
        renderLock.lock()
        defer { renderLock.unlock() }
        guard let pdf = PDFDocument(url: source), let cg = CGPDFDocument(source as CFURL) else { throw LayoutRenderError.cannotOpenSource }
        guard !pages.isEmpty else { throw LayoutRenderError.noPages }
        // The output is written to a temporary folder as the pages are made, not built up in memory: with the other pages
        // kept it is about as large as the source.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("peektran-layout-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        var written = folder.appendingPathComponent("pages.pdf")
        guard let consumer = CGDataConsumer(url: written as CFURL) else { throw LayoutRenderError.cannotCreateOutput }
        var defaultBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(consumer: consumer, mediaBox: &defaultBox, nil) else { throw LayoutRenderError.cannotCreateOutput }

        var results: [LayoutPageResult] = []
        var carried: [AnnotationCarrier.Entry] = []
        var linkCounts: [Int: AnnotationCarrier.Counts] = [:]
        let outputSources = Set(pages.map(\.pageNumber))
        var textLayerOmitted = false
        for input in pages {
            try autoreleasepool {
                guard let page = pdf.page(at: input.pageNumber - 1), let cgPage = cg.page(at: input.pageNumber) else { return }
                // Annotations are not drawn: a link's border would show under a cover. The source's links and other annotations are
                // put on the output separately (`AnnotationCarrier`, design doc section 19).
                page.displaysAnnotations = false
                let box = page.bounds(for: .cropBox)
                var result = LayoutPageResult(pageNumber: input.pageNumber, status: .original(.nothingToTranslate), items: [])
                var drawnPlan: LayoutPlan?

                if page.rotation != 0 {
                    result.status = .original(.rotatedPage)
                } else if !input.blocks.isEmpty {
                    let raster = PixelRaster(box: box, scale: 3) { page.draw(with: .cropBox, to: $0) }
                    var plan = LayoutPlanner.plan(input, raster: raster)
                    result.items = plan.items
                    if plan.drawnItems.isEmpty {
                        result.status = .original(.nothingToTranslate)
                    } else {
                        var issues = LayoutQualityChecker.check(plan: plan, blocks: input.blocks)
                        let firstIssues = issues
                        var round = 0
                        while !issues.isEmpty, round < options.selfCheckRepairRounds {
                            round += 1
                            // Of two blocks that overlap, the one with less text is given up.
                            let faulty = Set(issues.map { issue -> String in
                                let sizes = issue.involvedIDs.compactMap { id in
                                    plan.drawnItems.first { $0.id == id || $0.blockIDs.contains(id) }.map { (id, $0.source.count) }
                                }
                                return sizes.min { $0.1 < $1.1 }?.0 ?? issue.culprit
                            })
                            var demoted = false
                            for index in plan.items.indices where plan.items[index].status == .drawn
                                && (faulty.contains(plan.items[index].id) || !faulty.isDisjoint(with: plan.items[index].blockIDs)) {
                                plan.items[index].demote()
                                demoted = true
                            }
                            if !demoted { break }
                            issues = plan.drawnItems.isEmpty ? [] : LayoutQualityChecker.check(plan: plan, blocks: input.blocks)
                            if plan.drawnItems.isEmpty { break }
                        }
                        result.items = plan.items
                        if plan.drawnItems.isEmpty {
                            result.status = .original(.qualityCheckFailed(firstIssues))
                        } else if issues.isEmpty { result.status = .translated; drawnPlan = plan }
                        else { result.status = .original(.qualityCheckFailed(firstIssues)) }
                    }
                }
                results.append(result)
                let entry = AnnotationCarrier.Entry(sourcePage: page, sourceNumber: input.pageNumber, translated: drawnPlan != nil, box: box, rotated: page.rotation != 0)
                carried.append(entry)

                var mediaBox = CGRect(origin: .zero, size: page.rotation == 0 ? box.size : rotatedSize(box.size, page.rotation))
                let pageInfo = [kCGPDFContextMediaBox as String: Data(bytes: &mediaBox, count: MemoryLayout<CGRect>.size)] as CFDictionary
                context.beginPDFPage(pageInfo)
                if let plan = drawnPlan {
                    let textAllowed = allowedToEmbed(fonts(in: plan), options: options)
                    if !textAllowed { textLayerOmitted = true }
                    if options.rasterize || !textAllowed {
                        try drawRasterised(page: page, box: box, plan: plan, drawText: !textAllowed, options: options, in: context)
                        if textAllowed {
                            if allowedToEmbed([Self.hiddenFontName], options: options) { drawHiddenText(input.lines, plan: plan, box: box, in: context) }
                            drawText(plan, box: box, in: context)
                        }
                    } else {
                        drawVector(cgPage: cgPage, box: box, plan: plan, in: context)
                    }
                }
                // A page kept as it was stays blank here (a place for links to point at): the source page itself takes its
                // place below, copied rather than drawn, so that its text stays as it was.
                if options.keepAnnotations {
                    AnnotationCarrier.addDestination(for: entry, in: context)
                    if drawnPlan != nil {
                        linkCounts[input.pageNumber] = AnnotationCarrier.writeLinks(of: entry, outputSources: outputSources, in: context)
                    }
                }
                context.endPDFPage()
            }
        }
        context.closePDF()
        if options.keepAnnotations {
            let annotated = folder.appendingPathComponent("annotated.pdf")
            let carriedOver = AnnotationCarrier.carry(output: written, to: annotated, entries: carried)
            if carriedOver.wrote { written = annotated }
            for index in results.indices {
                let counts = carriedOver.counts[results[index].pageNumber] ?? AnnotationCarrier.Counts()
                let links = linkCounts[results[index].pageNumber] ?? AnnotationCarrier.Counts()
                results[index].annotationsCopied = counts.copied + links.copied
                results[index].annotationsDropped = counts.dropped + links.dropped
            }
        }
        // Drawing also loses the bookmarks.
        if carried.contains(where: { !$0.translated }) || PDFPageAssembler.hasOutline(cg) {
            guard let drawn = CGPDFDocument(written as CFURL), drawn.numberOfPages == carried.count else { throw LayoutRenderError.cannotCreateOutput }
            let parts = carried.enumerated().compactMap { index, entry -> PDFPageAssembler.Page? in
                guard let place = drawn.page(at: index + 1), let original = cg.page(at: entry.sourceNumber) else { return nil }
                return entry.translated
                    // A translated page starts at (0, 0): places on it given by the source move with that.
                    ? PDFPageAssembler.Page(document: drawn, number: index + 1, aliases: [original], offset: entry.box.origin)
                    : PDFPageAssembler.Page(document: cg, number: entry.sourceNumber, aliases: [place], keepAnnotations: options.keepAnnotations)
            }
            guard parts.count == carried.count else { throw LayoutRenderError.cannotCreateOutput }
            let assembled = folder.appendingPathComponent("assembled.pdf")
            let counts = try PDFPageAssembler.write(parts, catalogSource: cg, to: assembled)
            written = assembled
            for (index, entry) in carried.enumerated() where !entry.translated {
                guard let result = results.firstIndex(where: { $0.pageNumber == entry.sourceNumber }) else { continue }
                results[result].annotationsCopied = counts[index].copied
                results[result].annotationsDropped = counts[index].dropped
            }
        }
        // A full disk cuts the file short without an error from Core Graphics.
        guard PDFDocument(url: written)?.pageCount == carried.count,
              // Mapped, so its size costs no memory; the mapping outlives the folder.
              let data = try? Data(contentsOf: written, options: .alwaysMapped) else { throw LayoutRenderError.cannotCreateOutput }
        return LayoutRenderResult(data: data, pages: results, textLayerOmitted: textLayerOmitted)
    }

    // MARK: - Drawing

    private static func rotatedSize(_ size: CGSize, _ rotation: Int) -> CGSize {
        rotation % 180 == 0 ? size : CGSize(width: size.height, height: size.width)
    }

    private static func copy(cgPage: CGPDFPage, box: CGRect, in context: CGContext) {
        context.saveGState()
        let target = CGRect(origin: .zero, size: rotatedSize(box.size, Int(cgPage.rotationAngle)))
        if cgPage.rotationAngle == 0 {
            context.translateBy(x: -box.minX, y: -box.minY)
            context.drawPDFPage(cgPage)
        } else {
            context.concatenate(cgPage.getDrawingTransform(.cropBox, rect: target, rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(cgPage)
        }
        context.restoreGState()
    }

    private static func drawVector(cgPage: CGPDFPage, box: CGRect, plan: LayoutPlan, in context: CGContext) {
        copy(cgPage: cgPage, box: box, in: context)
        context.saveGState()
        context.translateBy(x: -box.minX, y: -box.minY)
        paintCovers(plan, in: context)
        context.restoreGState()
        drawText(plan, box: box, in: context)
    }

    private static func paintCovers(_ plan: LayoutPlan, in context: CGContext) {
        for item in plan.drawnItems {
            for (rect, color) in zip(item.covers, item.coverColors) {
                context.setFillColor(color.deviceColor)
                context.fill(rect)
            }
        }
    }

    private static func drawText(_ plan: LayoutPlan, box: CGRect, in context: CGContext) {
        context.saveGState()
        context.translateBy(x: -box.minX, y: -box.minY)
        for item in plan.drawnItems {
            guard let style = item.style, let text = item.translation else { continue }
            LayoutTypesetter.draw(text: text, style: style, rects: item.frames, in: context)
        }
        context.restoreGState()
    }

    private static let hiddenFontName = "Helvetica"

    /// A rasterised page is a picture: the original lines that were not covered by a translation are put on it as invisible
    /// text, so that what is still readable there can also be selected, searched and copied.
    private static func drawHiddenText(_ lines: [LayoutLine], plan: LayoutPlan, box: CGRect, in context: CGContext) {
        let covers = plan.drawnItems.flatMap(\.covers)
        context.saveGState()
        context.translateBy(x: -box.minX, y: -box.minY)
        context.setTextDrawingMode(.invisible)
        for line in lines where !covers.contains(where: { $0.contains(CGPoint(x: line.bounds.midX, y: line.bounds.midY)) }) {
            let text = [line.text, line.trailingMark].compactMap { $0 }.joined(separator: " ")
            let sideways = line.bounds.height > 2 * line.bounds.width && text.count >= 4
            let length = sideways ? line.bounds.height : line.bounds.width
            let thickness = sideways ? line.bounds.width : line.bounds.height
            let font = CTFontCreateWithName(hiddenFontName as CFString, max(1, thickness * 0.8), nil)
            let typeset = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
            let width = CGFloat(CTLineGetTypographicBounds(typeset, nil, nil, nil))
            guard width > 0, length > 0 else { continue }
            context.saveGState()
            if sideways {
                context.translateBy(x: line.bounds.maxX - thickness * 0.22, y: line.bounds.minY)
                context.rotate(by: .pi / 2)
            } else {
                context.translateBy(x: line.bounds.minX, y: line.bounds.minY + thickness * 0.22)
            }
            context.scaleBy(x: length / width, y: 1)
            context.textPosition = .zero
            CTLineDraw(typeset, context)
            context.restoreGState()
        }
        context.restoreGState()
    }

    /// The page with its covers as a JPEG picture; the translation is real text on top unless `drawText` puts it in the picture too.
    private static func drawRasterised(page: PDFPage, box: CGRect, plan: LayoutPlan, drawText: Bool,
                                       options: LayoutRenderOptions, in context: CGContext) throws {
        let scale = options.dpi / 72
        let width = Int((box.width * scale).rounded(.up)), height = Int((box.height * scale).rounded(.up))
        guard let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw LayoutRenderError.cannotCreateOutput
        }
        bitmap.setFillColor(CGColor(gray: 1, alpha: 1))
        bitmap.fill(CGRect(x: 0, y: 0, width: width, height: height))
        bitmap.scaleBy(x: scale, y: scale)
        bitmap.translateBy(x: -box.minX, y: -box.minY)
        page.draw(with: .cropBox, to: bitmap)
        paintCovers(plan, in: bitmap)
        if drawText {
            for item in plan.drawnItems {
                if let style = item.style, let text = item.translation { LayoutTypesetter.draw(text: text, style: style, rects: item.frames, in: bitmap) }
            }
        }
        guard let image = bitmap.makeImage(), let jpeg = jpegData(image, quality: options.jpegQuality),
              let source = CGImageSourceCreateWithData(jpeg as CFData, nil), let picture = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw LayoutRenderError.cannotCreateOutput
        }
        context.draw(picture, in: CGRect(origin: .zero, size: box.size))
    }

    private static func jpegData(_ image: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    // MARK: - Fonts

    private static func fonts(in plan: LayoutPlan) -> Set<String> {
        var names = Set<String>()
        for item in plan.drawnItems {
            guard let style = item.style else { continue }
            names.insert(LayoutTypesetter.fontName(serif: style.serif, bold: style.bold))
            if style.trailingMark != nil { names.insert(LayoutTypesetter.sansRegular) }
        }
        return names
    }

    private static func allowedToEmbed(_ fonts: Set<String>, options: LayoutRenderOptions) -> Bool {
        fonts.allSatisfy { options.fontPermission($0).allowsEmbeddingForReading }
    }
}
