import CoreGraphics
import Foundation

/// The page self-check (design section 7), on plain values. A page is written only if this finds nothing.
public enum LayoutQualityChecker {
    /// Adjacent lines of text touch at their boxes; a box may be this share of the font size inside another.
    static let overlapTolerance: CGFloat = 0.25

    public static func check(plan: LayoutPlan, blocks: [LayoutBlock]) -> [LayoutIssue] {
        var issues: [LayoutIssue] = []
        let drawn = plan.drawnItems
        let kept = plan.items.filter { $0.status != .drawn }

        for item in drawn {
            guard let style = item.style else { continue }
            // overflow: the text is no taller than its frame, give or take the descent
            for (index, frame) in item.frames.enumerated() where index < item.usedHeights.count {
                if item.usedHeights[index] > frame.height + 0.3 * style.size + 0.01 { issues.append(.overflow(id: item.id)); break }
            }
            // missing text behind a cover
            if item.translation?.isEmpty ?? true { issues.append(.untranslated(id: item.id)) }
            // size floor
            if style.size < item.minimumSize - 0.001 { issues.append(.belowMinimumSize(id: item.id)) }
            // covers stay on the page and off English that stays
            if item.covers.contains(where: { !plan.box.insetBy(dx: -0.01, dy: -0.01).contains($0) }) {
                issues.append(.coverOutsidePage(id: item.id))
            }
            let keptBoxes = kept.flatMap(\.lineBounds) + plan.untouchedBounds
            for cover in item.covers where keptBoxes.contains(where: { cover.intersects(core(of: $0)) }) {
                issues.append(.coverOfKeptText(id: item.id)); break
            }
        }

        // every block that should be translated is either drawn or kept with a reason
        let known = Set(plan.items.flatMap(\.blockIDs))
        for block in blocks where block.translate && !known.contains(block.id) { issues.append(.untranslated(id: block.id)) }

        // overlap of the set text with other set text, and with English that stays
        let boxes: [(id: String, rect: CGRect)] = drawn.flatMap { item -> [(String, CGRect)] in
            guard let style = item.style else { return [] }
            return item.frames.enumerated().compactMap { index, frame in
                guard index < item.usedHeights.count else { return nil }
                let used = item.usedHeights[index]
                let inset = overlapTolerance * style.size
                let rect = CGRect(x: frame.minX, y: frame.maxY - used, width: frame.width, height: used).insetBy(dx: 0, dy: inset)
                return rect.isEmpty ? nil : (item.id, rect)
            }
        }
        var reported = Set<String>()
        for (i, a) in boxes.enumerated() {
            for b in boxes[(i + 1)...] where a.id != b.id && a.rect.intersects(b.rect) {
                if reported.insert(a.id + "|" + b.id).inserted { issues.append(.overlap(id: a.id, with: b.id)) }
            }
            for other in kept where other.lineBounds.contains(where: { a.rect.intersects(core(of: $0)) }) {
                if reported.insert(a.id + "|" + other.id).inserted { issues.append(.overlap(id: a.id, with: other.id)) }
            }
            if plan.untouchedBounds.contains(where: { a.rect.intersects(core(of: $0)) }) {
                if reported.insert(a.id + "|untouched").inserted { issues.append(.overlap(id: a.id, with: "untouched")) }
            }
        }
        return issues
    }

    /// The part of a line's box that is surely ink, so boxes that merely touch at the edges are not overlaps.
    private static func core(of rect: CGRect) -> CGRect { rect.insetBy(dx: 1, dy: min(rect.height * 0.2, 2)) }

    /// Rasterised pages promise a text layer without the English: true if a drawn item's English is found in `text`.
    public static func residualEnglish(in text: String, plan: LayoutPlan) -> [LayoutIssue] {
        let haystack = normalised(text)
        return plan.drawnItems.compactMap { item in
            let needle = String(normalised(item.source).prefix(30))
            return needle.count >= 8 && haystack.contains(needle) ? .englishStillInTextLayer(id: item.id) : nil
        }
    }

    private static func normalised(_ text: String) -> String {
        text.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "\u{00AD}" }).joined(separator: " ")
    }
}
