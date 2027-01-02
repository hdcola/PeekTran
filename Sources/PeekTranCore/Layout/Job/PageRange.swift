import Foundation

/// The page box's text ("5,6,19-28"), read into a list of pages. Pages are file page numbers, 1-based, as PDFKit
/// counts them (not the page numbers printed in a magazine).
public enum PageRangeError: Error, Equatable, Sendable {
    case empty
    /// A piece that is not a number or a range; carries the piece.
    case invalid(String)
    case zeroOrNegative(String)
    /// `from` is after `to` ("9-5").
    case reversed(from: Int, to: Int)
    case outOfRange(page: Int, pageCount: Int)
    /// More pages than one job takes.
    case tooMany(count: Int, limit: Int)
}

public struct PageSelection: Equatable, Sendable {
    /// One job takes at most this many pages; more must be split.
    public static let maximumPages = 300
    /// Above this many pages the job asks once before it starts.
    public static let confirmationThreshold = 20

    /// In file order, each page once.
    public let pages: [Int]
    public var count: Int { pages.count }
    public var needsConfirmation: Bool { pages.count > Self.confirmationThreshold }

    public init(pages: [Int]) { self.pages = pages }

    /// The pages as the box takes them back: "5,6,19-28".
    public var text: String {
        var runs: [(Int, Int)] = []
        for page in pages {
            if let last = runs.last, page == last.1 + 1 { runs[runs.count - 1].1 = page } else { runs.append((page, page)) }
        }
        return runs.map { $0.0 == $0.1 ? "\($0.0)" : $0.1 == $0.0 + 1 ? "\($0.0),\($0.1)" : "\($0.0)-\($0.1)" }.joined(separator: ",")
    }

    /// Accepts ASCII and full-width commas, semicolons and whitespace between pieces, and hyphen, en dash, em dash and the
    /// full-width dash inside a range. Overlaps and repeats collapse; the result is in file order whatever the typing order.
    public static func parse(_ text: String, pageCount: Int, limit: Int = maximumPages) throws -> PageSelection {
        let separators = CharacterSet(charactersIn: ",;，；、").union(.whitespacesAndNewlines)
        let pieces = text.components(separatedBy: separators).filter { !$0.isEmpty }
        guard !pieces.isEmpty else { throw PageRangeError.empty }
        var chosen = Set<Int>()
        for piece in pieces {
            let normalised = piece.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? piece
            let dashes = CharacterSet(charactersIn: "-–—－﹣")
            let parts = normalised.components(separatedBy: dashes)
            guard parts.count <= 2, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }) else {
                // "-3" and "3-" and "a" and "1-2-3" all land here; a lone leading minus is reported as a number below
                if normalised.hasPrefix("-"), Int(normalised) != nil { throw PageRangeError.zeroOrNegative(piece) }
                throw PageRangeError.invalid(piece)
            }
            let numbers = parts.compactMap { Int($0) }
            guard numbers.count == parts.count else { throw PageRangeError.invalid(piece) }
            if numbers.contains(0) { throw PageRangeError.zeroOrNegative(piece) }
            let (first, last) = (numbers[0], numbers[numbers.count - 1])
            if first > last { throw PageRangeError.reversed(from: first, to: last) }
            for page in [first, last] where page > pageCount { throw PageRangeError.outOfRange(page: page, pageCount: pageCount) }
            chosen.formUnion(first...last)
            if chosen.count > limit { throw PageRangeError.tooMany(count: chosen.count, limit: limit) }
        }
        return PageSelection(pages: chosen.sorted())
    }
}
