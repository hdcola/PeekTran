import Foundation
import PDFKit

/// Puts the source pages' annotations back on the translated pages of the output. They are drawn with annotations off (a link's
/// border would show under a cover), so the output starts without them; afterwards, for each of them:
/// - links are written with the page (no border, clicking works); a link to a page that is not in the output is left out;
/// - on a page that was translated, markup that sits on the English words (highlight, underline, strike-out, squiggly) is dropped,
///   because the words moved; notes, stamps, drawings, form fields and the like do not depend on the words and are copied;
/// A page kept as it was is copied from the source with its annotations (`PDFPageAssembler`).
enum AnnotationCarrier {
    struct Entry {
        var sourcePage: PDFPage
        var sourceNumber: Int
        var translated: Bool
        var box: CGRect
        var rotated: Bool
    }

    struct Counts: Equatable {
        var copied = 0
        var dropped = 0
    }

    static let wordMarkup: Set<String> = ["Highlight", "Underline", "StrikeOut", "Squiggly"]

    /// Writes the output with its annotations to `destination`. `wrote` is false when there was nothing to copy, or the output
    /// could not be read or written: the caller keeps `output`.
    static func carry(output: URL, to destination: URL, entries: [Entry]) -> (wrote: Bool, counts: [Int: Counts]) {
        guard let document = PDFDocument(url: output), document.pageCount == entries.count else { return (false, [:]) }
        var counts: [Int: Counts] = [:]
        var changed = false
        for (index, entry) in entries.enumerated() {
            // A page kept as it was is copied from the source with its annotations (`PDFPageAssembler`).
            guard entry.translated, let target = document.page(at: index) else { continue }
            var count = Counts()
            for annotation in entry.sourcePage.annotations {
                let type = normalized(annotation.type)
                if type == "Popup" || type == "Link" { continue }
                if entry.rotated { count.dropped += 1; continue }
                if wordMarkup.contains(type) { count.dropped += 1; continue }
                guard let copy = annotation.copy() as? PDFAnnotation else { count.dropped += 1; continue }
                copy.bounds = annotation.bounds.offsetBy(dx: -entry.box.minX, dy: -entry.box.minY)
                target.addAnnotation(copy)
                count.copied += 1
                changed = true
            }
            if count != Counts() { counts[entry.sourceNumber] = count }
        }
        return (changed && document.write(to: destination), counts)
    }

    static func normalized(_ type: String?) -> String {
        guard let type else { return "" }
        return type.hasPrefix("/") ? String(type.dropFirst()) : type
    }

    // MARK: - Links, written while the page is drawn

    /// Links are written by Core Graphics as the page is drawn (a web address, or a named destination on the output page that
    /// came from the target source page), so they have no border and nothing has to be rewritten afterwards. A link to a page that
    /// is not in the output is not written. Returns how many links were written and how many were left out.
    static func writeLinks(of entry: Entry, outputSources: Set<Int>, in context: CGContext) -> Counts {
        var counts = Counts()
        for annotation in entry.sourcePage.annotations where normalized(annotation.type) == "Link" {
            if entry.rotated { counts.dropped += 1; continue }
            let rect = annotation.bounds.offsetBy(dx: -entry.box.minX, dy: -entry.box.minY)
            var destination = annotation.destination
            if destination == nil, let goTo = annotation.action as? PDFActionGoTo { destination = goTo.destination }
            if let destination {
                guard let page = destination.page, let document = page.document else { counts.dropped += 1; continue }
                let number = document.index(for: page) + 1
                guard outputSources.contains(number) else { counts.dropped += 1; continue }
                context.setDestination(name(forSourcePage: number) as CFString, for: rect)
                counts.copied += 1
            } else if let url = (annotation.action as? PDFActionURL)?.url ?? annotation.url {
                context.setURL(url as CFURL, for: rect)
                counts.copied += 1
            } else {
                counts.dropped += 1
            }
        }
        return counts
    }

    /// The place links to a source page jump to: the top of the output page made from it.
    static func addDestination(for entry: Entry, in context: CGContext) {
        let top = entry.box.height
        context.addDestination(name(forSourcePage: entry.sourceNumber) as CFString, at: CGPoint(x: 0, y: top))
    }

    static func name(forSourcePage number: Int) -> String { "peektran-p\(number)" }
}
