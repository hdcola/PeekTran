import CoreGraphics
import Foundation

// The value types of the layout-preserving PDF translation engine (design: Docs/PDF_LAYOUT_DESIGN.md,
// section 4). Everything here is plain data: the planner, the quality checker and the tests work on
// these without a PDF. Coordinates are PDF user space of the page's crop box, origin at its bottom left.

/// What a block of text is on the page. Decided by the page-image analysis (a later step); the engine
/// only uses it for the smallest size a translation may be set in.
public enum LayoutRole: String, Codable, Sendable, CaseIterable {
    case kicker, headline, standfirst, byline, body, subhead, pullquote, caption
    case chartTitle = "chart_title"
    case chartLabel = "chart_label"
    case sourceNote = "source_note"
    case runningHead = "running_head"
    case pageNumber = "page_number"
    case sidebar, other

    /// Text that runs on from one column to the next. A paragraph's continuation is looked for among these; a chart title,
    /// a running head, a page number or a printer's code between two halves of a paragraph is not part of it.
    public var isRunningText: Bool {
        switch self {
        case .body, .sidebar, .standfirst, .pullquote, .caption: return true
        default: return false
        }
    }

    /// Roles whose translation is fixed by what they are, not by the model's choice: running heads and page numbers stay as
    /// they are (a date or issue name is not text to translate, and the model chose differently from page to page).
    public var isNeverTranslated: Bool { self == .runningHead || self == .pageNumber }

    /// Chart text and source notes are set small to begin with; they may shrink less, and never below a legible size.
    public var isChartText: Bool { self == .chartTitle || self == .chartLabel || self == .sourceNote }

    /// The smallest size a translation may be set in, as a share of the original size (design 4.5).
    public var minimumScale: CGFloat { isChartText ? 0.7 : 0.75 }

    /// An absolute floor in points; below it a translation is not legible, so the English stays.
    public var minimumPoints: CGFloat { isChartText ? 5.5 : 0 }
}

public struct LayoutColor: Equatable, Hashable, Sendable {
    public var red: Double, green: Double, blue: Double
    public init(red: Double, green: Double, blue: Double) { self.red = red; self.green = green; self.blue = blue }
    public static let nearBlack = LayoutColor(red: 0.1, green: 0.1, blue: 0.1)
    var cgColor: CGColor { CGColor(red: red, green: green, blue: blue, alpha: 1) }
    /// For covers: the numbers were read from pixels in device RGB, so they are painted back in device RGB. Through sRGB
    /// the same numbers come out lighter (a grey of 220 became 226).
    var deviceColor: CGColor { CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [CGFloat(red), CGFloat(green), CGFloat(blue), 1])! }
    /// Colours compared to the nearest 1/100 so a line's anti-aliased attribute noise does not split a vote.
    var key: String { String(format: "%.2f,%.2f,%.2f", red, green, blue) }
}

/// One line of the page's text layer, with the bullet-like marks split off.
public struct LayoutLine: Equatable, Sendable {
    public var id: String
    /// The words of the line, without the marks below.
    public var text: String
    /// The box of `text` plus the trailing mark. A leading mark is outside it: it stays where it is.
    public var bounds: CGRect
    /// The font size most of the line is set in.
    public var size: CGFloat
    public var color: LayoutColor
    /// `▸`, `■`, `⏩`… at the start of the line. Not translated, not covered, not redrawn.
    public var leadingMark: String?
    /// A mark at the end of the line (`■` closing an article). Covered with the line and drawn again after the translation.
    public var trailingMark: String?
    public var trailingMarkColor: LayoutColor?
    /// What the PDF's own fonts say about the line (nil: not known). The page analysis only guesses these from the image.
    public var fontSerif: Bool?
    public var fontBold: Bool?
    /// The numbers of a table row, split off the words beside them: they stay where they are, in no block.
    public var isColumnValue = false
    /// The title of a numbered list's entry, its number split off (`isColumnValue`): translated and placed on its own.
    public var isListEntry = false

    public init(id: String, text: String, bounds: CGRect, size: CGFloat, color: LayoutColor = .nearBlack,
                leadingMark: String? = nil, trailingMark: String? = nil, trailingMarkColor: LayoutColor? = nil) {
        self.id = id; self.text = text; self.bounds = bounds; self.size = size; self.color = color
        self.leadingMark = leadingMark; self.trailingMark = trailingMark; self.trailingMarkColor = trailingMarkColor
    }
}

/// Lines that belong together, in reading order. The analysis step (a model looking at the page image) only
/// groups line ids and labels them; sizes, colours and positions always come from the PDF.
public struct LayoutBlock: Equatable, Sendable {
    public var id: String
    public var role: LayoutRole
    public var lineIDs: [String]
    public var bold: Bool
    public var serif: Bool
    /// False for chart axes, formulas, code, page numbers: left as they are.
    public var translate: Bool
    /// The paragraph goes on in the next block (the next column). Such blocks are translated as one text
    /// and set through chained frames; the text is given under the id of the first block of the chain.
    public var continuesNext: Bool

    public init(id: String, role: LayoutRole = .body, lineIDs: [String], bold: Bool = false, serif: Bool = false,
                translate: Bool = true, continuesNext: Bool = false) {
        self.id = id; self.role = role; self.lineIDs = lineIDs; self.bold = bold; self.serif = serif
        self.translate = translate; self.continuesNext = continuesNext
    }
}

/// Everything the engine needs to rebuild one page.
public struct LayoutPageInput: Sendable {
    /// 1-based page number in the source document.
    public var pageNumber: Int
    public var box: CGRect
    public var lines: [LayoutLine]
    public var blocks: [LayoutBlock]
    /// Translation per block id (the first block of a chain carries the whole chain's text).
    public var translations: [String: String]

    public init(pageNumber: Int, box: CGRect, lines: [LayoutLine], blocks: [LayoutBlock], translations: [String: String]) {
        self.pageNumber = pageNumber; self.box = box; self.lines = lines; self.blocks = blocks; self.translations = translations
    }
}

public enum LayoutKeepReason: String, Sendable, Equatable {
    /// The analysis said not to translate it.
    case notTranslatable
    /// It should be translated but no usable translation came.
    case missingTranslation
    /// The background around the lines is not one colour (photo, gradient): a cover would show.
    case busyBackground
    /// The translation does not fit at or above the smallest legible size.
    case belowMinimumSize
    case sidewaysText
    case unknownLines
    /// It was drawn in the plan but the self-check found a problem with it (overflow, overlap…): it stays as it was and the rest of the page is kept.
    case failedSelfCheck
}

public struct LayoutTextStyle: Equatable, Sendable {
    public var serif: Bool
    public var bold: Bool
    public var size: CGFloat
    /// Line height in points.
    public var lineHeight: CGFloat
    public var color: LayoutColor
    public var trailingMark: String?
    public var trailingMarkColor: LayoutColor?
}

/// A block (or a chain of blocks set as one text) decided on: either redrawn in Chinese or left alone.
extension LayoutItem {
    /// Gives up drawing this item: it stays as it was (no covers, no frames).
    public mutating func demote() {
        status = .kept(.failedSelfCheck)
        translation = nil; covers = []; coverColors = []; frames = []; style = nil; usedHeights = []
    }
}

public struct LayoutItem: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        case drawn
        case kept(LayoutKeepReason)
    }
    /// Id of the first block of the chain.
    public var id: String
    public var blockIDs: [String]
    public var role: LayoutRole
    public var status: Status
    /// What the English lines said, joined (for the residue check and for reports).
    public var source: String
    public var translation: String?
    /// Rectangles to paint over (one per line). Empty unless `drawn`.
    public var covers: [CGRect]
    public var coverColors: [LayoutColor]
    /// The text frames the translation flows through, in order (one per block in the chain). Empty unless `drawn`.
    public var frames: [CGRect]
    public var style: LayoutTextStyle?
    /// The height the text takes in each frame.
    public var usedHeights: [CGFloat]
    /// The boxes of the English lines (before any cover grows them).
    public var lineBounds: [CGRect]
    public var originalSize: CGFloat
    public var minimumSize: CGFloat
}

public enum LayoutPageStatus: Equatable, Sendable {
    /// The page was rebuilt with translated blocks.
    case translated
    /// The page is copied as it was.
    case original(LayoutPageOriginalReason)
}

public enum LayoutPageOriginalReason: Equatable, Sendable {
    /// Nothing on it to translate (or the analysis marked everything "do not translate").
    case nothingToTranslate
    /// The self-check found a problem; the page stays as it was rather than half-translated.
    case qualityCheckFailed([LayoutIssue])
    case rotatedPage
    case notRequested
}

public struct LayoutPlan: Equatable, Sendable {
    public var pageNumber: Int
    public var box: CGRect
    public var items: [LayoutItem]
    /// Boxes of lines no block claimed. They stay as they are.
    public var untouchedBounds: [CGRect]
    public var drawnItems: [LayoutItem] { items.filter { $0.status == .drawn } }
}

public struct LayoutPageResult: Equatable, Sendable {
    public var pageNumber: Int
    public var status: LayoutPageStatus
    public var items: [LayoutItem]
    /// Annotations of the source page put on the output page, and those that were not (markup on translated words, links to pages
    /// that are not in the output, anything on a rotated page).
    public var annotationsCopied = 0
    public var annotationsDropped = 0
    /// Blocks kept in English, with why (the page report).
    public var keptCount: Int { items.filter { $0.status != .drawn }.count }
}

public enum LayoutIssue: Equatable, Sendable {
    case overflow(id: String)
    case overlap(id: String, with: String)
    case untranslated(id: String)
    case belowMinimumSize(id: String)
    case coverOutsidePage(id: String)
    case coverOfKeptText(id: String)
    case englishStillInTextLayer(id: String)

    /// The block to give up to fix the issue: for an overlap only one of the two (the other is then free of it).
    public var culprit: String { involvedIDs[0] }

    /// The blocks the issue is about.
    public var involvedIDs: [String] {
        switch self {
        case .overlap(let id, let other): return [id, other]
        case .overflow(let id), .untranslated(let id), .belowMinimumSize(let id), .coverOutsidePage(let id),
             .coverOfKeptText(let id), .englishStillInTextLayer(let id): return [id]
        }
    }

    /// Short, text-free description (ids and kinds only) for the page report.
    public var summary: String {
        switch self {
        case .overflow(let id): return "overflow(\(id))"
        case .overlap(let id, let other): return "overlap(\(id),\(other))"
        case .untranslated(let id): return "untranslated(\(id))"
        case .belowMinimumSize(let id): return "belowMinimumSize(\(id))"
        case .coverOutsidePage(let id): return "coverOutsidePage(\(id))"
        case .coverOfKeptText(let id): return "coverOfKeptText(\(id))"
        case .englishStillInTextLayer(let id): return "englishStillInTextLayer(\(id))"
        }
    }
}
