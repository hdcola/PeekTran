import CoreGraphics
import Darwin
import Foundation
import PDFKit

/// Which pages of the original a saved Keep layout PDF holds, noted on the file as an extended attribute (the PDF's bytes
/// are not touched). It stays with the file when it is moved or copied on this Mac; uploading or mailing it may drop it,
/// and files saved by earlier versions never had it: `PDFFilePair.matchPages` then works it out from the pages.
public struct SourcePagesMark: Codable, Equatable, Sendable {
    static let attribute = "org.hdcola.peektran.sourcePages"

    public var sourcePageCount: Int
    /// The original's page (1-based) behind each page of the file.
    public var pages: [Int]

    public init(sourcePageCount: Int, pages: [Int]) { self.sourcePageCount = sourcePageCount; self.pages = pages }

    /// Best effort: a volume without extended attributes only loses the shortcut.
    public func write(to url: URL) {
        guard !pages.isEmpty, let data = try? JSONEncoder().encode(self) else { return }
        _ = data.withUnsafeBytes { setxattr(url.path, Self.attribute, $0.baseAddress, data.count, 0, 0) }
    }

    public static func read(from url: URL) -> SourcePagesMark? {
        let size = getxattr(url.path, attribute, nil, 0, 0, 0)
        guard size > 0, size < 1 << 20 else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(url.path, attribute, $0.baseAddress, size, 0, 0) }
        return read == size ? try? JSONDecoder().decode(SourcePagesMark.self, from: data) : nil
    }
}

public enum PDFPairError: Error, Equatable, LocalizedError {
    case cannotOpen(String)
    case notAllowed(String)
    case passwordProtected(String)
    case noPages(String)
    case sameFile
    case translationLonger(translation: Int, original: Int)

    public var errorDescription: String? {
        switch self {
        case .cannotOpen(let name): return String(localized: "“\(name)” could not be opened. It may be damaged or not a PDF.")
        case .notAllowed(let name): return String(localized: "PeekTran is not allowed to read “\(name)”. Choose the file yourself, or allow access to its folder in System Settings → Privacy & Security → Files and Folders.")
        case .passwordProtected(let name): return String(localized: "“\(name)” is protected by a password. Open it in Preview, save a copy without the password, and choose that copy.")
        case .noPages(let name): return String(localized: "“\(name)” has no pages.")
        case .sameFile: return String(localized: "The same file is chosen twice. Choose the original and its translation.")
        case .translationLonger(let translation, let original):
            return String(localized: "The translation (\(PageWords.pages(translation))) has more pages than the original (\(PageWords.pages(original))). Did you choose the files the wrong way round?")
        }
    }
}

/// An original PDF and a translated PDF made from it, opened from disk for the side-by-side view.
public struct PDFFilePair: Equatable, Sendable {
    public let original: URL
    public let translation: URL
    public let originalPageCount: Int
    public let translationPageCount: Int

    public static func open(original: URL, translation: URL) throws -> PDFFilePair {
        if original.standardizedFileURL.resolvingSymlinksInPath() == translation.standardizedFileURL.resolvingSymlinksInPath() {
            throw PDFPairError.sameFile
        }
        let counts = try [original, translation].map { url -> Int in
            let name = url.lastPathComponent
            guard let document = PDFDocument(url: url) else {
                throw isRefused(url) ? PDFPairError.notAllowed(name) : PDFPairError.cannotOpen(name)
            }
            guard !document.isLocked else { throw PDFPairError.passwordProtected(name) }
            guard document.pageCount > 0 else { throw PDFPairError.noPages(name) }
            return document.pageCount
        }
        guard counts[1] <= counts[0] else { throw PDFPairError.translationLonger(translation: counts[1], original: counts[0]) }
        return PDFFilePair(original: original, translation: translation, originalPageCount: counts[0], translationPageCount: counts[1])
    }

    /// macOS (or the file's permissions) does not let this app read it.
    private static func isRefused(_ url: URL) -> Bool {
        let file = Darwin.open(url.path, O_RDONLY)
        guard file < 0 else { close(file); return false }
        return errno == EPERM || errno == EACCES
    }

    /// Signs that the two were chosen the wrong way round: only the "original" carries our mark, or its name is the other's
    /// with something added (`report.zh-Hans.pdf` for `report.pdf`).
    public static func looksSwapped(original: URL, translation: URL) -> Bool {
        if SourcePagesMark.read(from: original) != nil, SourcePagesMark.read(from: translation) == nil { return true }
        let a = original.deletingPathExtension().lastPathComponent, b = translation.deletingPathExtension().lastPathComponent
        return a.hasPrefix(b + ".")
    }

    // MARK: - Which page is which

    public enum Basis: Equatable, Sendable {
        /// Both have the same number of pages: page n is page n.
        case samePageCount
        /// The translation says which pages it holds (`SourcePagesMark`).
        case recorded
        /// Worked out from how the pages look and the numbers and names on them, with every page clearly one.
        case matched
        /// Worked out, but at least one page could as well be another: the user has to check.
        case uncertain
        /// Typed by the user.
        case chosen
    }

    public struct Match: Equatable, Sendable {
        /// The original's page (1-based, ascending) for each page of the translation.
        public var pages: [Int]
        public var basis: Basis
        /// A page of the translation does not have the size of the page it is put beside.
        public var sizesDiffer: Bool

        public init(pages: [Int], basis: Basis, sizesDiffer: Bool) {
            self.pages = pages; self.basis = basis; self.sizesDiffer = sizesDiffer
        }
    }

    /// Reads every page when it has to work the pages out: not for the main thread. Throws `CancellationError`.
    public func matchPages() throws -> Match {
        guard let source = CGPDFDocument(original as CFURL), let target = CGPDFDocument(translation as CFURL) else {
            throw PDFPairError.cannotOpen(original.lastPathComponent)
        }
        func differ(_ pages: [Int]) -> Bool {
            pages.enumerated().contains { index, number in
                !Self.sameSize(Self.size(source.page(at: number)), Self.size(target.page(at: index + 1)))
            }
        }
        let everyPage = Array(1...originalPageCount)
        if translationPageCount == originalPageCount { return Match(pages: everyPage, basis: .samePageCount, sizesDiffer: differ(everyPage)) }
        if let mark = SourcePagesMark.read(from: translation), mark.sourcePageCount == originalPageCount,
           mark.pages.count == translationPageCount, mark.pages.first! >= 1, mark.pages.last! <= originalPageCount,
           zip(mark.pages, mark.pages.dropFirst()).allSatisfy({ $0 < $1 }), !differ(mark.pages) {
            return Match(pages: mark.pages, basis: .recorded, sizesDiffer: false)
        }

        let sources = try Self.features(original), targets = try Self.features(translation)
        // How much a number or a word tells: nothing when every page of the original has it.
        var seen: [String: Int] = [:]
        for page in sources { for token in page.tokens { seen[token, default: 0] += 1 } }
        let weight = seen.mapValues { log(Double(sources.count + 1) / Double($0)) }
        let scores: [[Double]] = try targets.map { target in
            try Task.checkCancellation()
            return sources.map { Self.score(target, $0, weight: weight) }
        }
        let (pages, certain) = Self.align(scores)
        return Match(pages: pages.map { $0 + 1 }, basis: certain ? .matched : .uncertain, sizesDiffer: differ(pages.map { $0 + 1 }))
    }

    static let minimumScore = 0.35
    static let minimumMargin = 0.04

    /// The best order-keeping choice of one column (original page) for each row (translated page), and whether every row's
    /// choice is clearly better than any other. Needs at least as many columns as rows.
    static func align(_ scores: [[Double]]) -> (columns: [Int], certain: Bool) {
        let rows = scores.count, columns = scores.first?.count ?? 0
        guard rows > 0, columns >= rows else { return ([], false) }
        let none = -Double.infinity
        // forward[i][j]: best total of rows 0...i with row i on column j. backward: the same for rows i... from the end.
        var forward = scores, backward = scores
        for i in 1..<rows {
            var best = none
            for j in 0..<columns {
                if j > 0 { best = max(best, forward[i - 1][j - 1]) }
                forward[i][j] = best + scores[i][j]
            }
        }
        for i in stride(from: rows - 2, through: 0, by: -1) {
            var best = none
            for j in stride(from: columns - 1, through: 0, by: -1) {
                if j < columns - 1 { best = max(best, backward[i + 1][j + 1]) }
                backward[i][j] = best + scores[i][j]
            }
        }
        var chosen: [Int] = []
        var from = 0
        for i in 0..<rows {
            var at = from, best = none
            for j in from..<(columns - (rows - 1 - i)) where backward[i][j] > best { best = backward[i][j]; at = j }
            chosen.append(at)
            from = at + 1
        }
        var certain = true
        for (i, column) in chosen.enumerated() {
            let total = forward[i][column] + backward[i][column] - scores[i][column]
            var other = none
            for j in 0..<columns where j != column { other = max(other, forward[i][j] + backward[i][j] - scores[i][j]) }
            if scores[i][column] < minimumScore || total - other < minimumMargin { certain = false }
        }
        return (chosen, certain)
    }

    struct Features {
        var size: CGSize
        /// A small grey picture of the page, brightness around zero and length one (all zero for a flat page).
        var picture: [Float]
        /// Numbers and Latin words on the page: translations keep most of them.
        var tokens: Set<String>
    }

    private static func features(_ url: URL) throws -> [Features] {
        guard let drawing = CGPDFDocument(url as CFURL), let text = PDFDocument(url: url) else { throw PDFPairError.cannotOpen(url.lastPathComponent) }
        return try (0..<drawing.numberOfPages).map { index in
            try Task.checkCancellation()
            return autoreleasepool {
                let page = drawing.page(at: index + 1)
                return Features(size: size(page), picture: picture(page), tokens: tokens(text.page(at: index)?.string ?? ""))
            }
        }
    }

    private static func size(_ page: CGPDFPage?) -> CGSize { page?.getBoxRect(.cropBox).size ?? .zero }
    private static func sameSize(_ a: CGSize, _ b: CGSize) -> Bool { abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2 }

    static func tokens(_ text: String) -> Set<String> {
        Set(text.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
            .filter { $0.count >= 3 || $0.allSatisfy(\.isNumber) }
            .map { $0.lowercased() })
    }

    private static func picture(_ page: CGPDFPage?) -> [Float] {
        let width = 40, height = 56
        var pixels = [UInt8](repeating: 255, count: width * height)
        pixels.withUnsafeMutableBytes { buffer in
            guard let page, let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            let box = page.getBoxRect(.cropBox)
            guard box.width > 0, box.height > 0 else { return }
            context.interpolationQuality = .high
            context.scaleBy(x: CGFloat(width) / box.width, y: CGFloat(height) / box.height)
            context.translateBy(x: -box.minX, y: -box.minY)
            context.drawPDFPage(page)
        }
        let mean = pixels.reduce(0) { $0 + Float($1) } / Float(pixels.count)
        let centred = pixels.map { Float($0) - mean }
        let length = centred.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return length > 1 ? centred.map { $0 / length } : centred.map { _ in 0 }
    }

    /// From -1 (cannot be this page) to 1.
    private static func score(_ translated: Features, _ source: Features, weight: [String: Double]) -> Double {
        guard sameSize(translated.size, source.size) else { return -1 }
        var look = 0.0
        for i in translated.picture.indices { look += Double(translated.picture[i] * source.picture[i]) }
        if translated.picture.allSatisfy({ $0 == 0 }) && source.picture.allSatisfy({ $0 == 0 }) { look = 1 }
        // Tokens the original does not have at all (added by the translation) say nothing either way.
        let total = translated.tokens.reduce(0) { $0 + (weight[$1] ?? 0) }
        guard total > 0 else { return look }
        let shared = translated.tokens.intersection(source.tokens).reduce(0) { $0 + (weight[$1] ?? 0) }
        return 0.4 * look + 0.6 * shared / total
    }
}
