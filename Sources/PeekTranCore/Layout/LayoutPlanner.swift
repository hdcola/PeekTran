import CoreGraphics
import Foundation

/// Turns a page's blocks and their translations into a plan: what to paint over, where to set which text at
/// what size, and what stays English. Nothing is drawn here; the plan is checked first
/// (`LayoutQualityChecker`) and only then written by `PDFLayoutRenderer`.
enum LayoutPlanner {
    /// How much of the ring around a line must be one colour for a cover to be safe.
    static let flatBackgroundShare = 0.7
    static let coverInsetX: CGFloat = 1.0
    static let coverInsetY: CGFloat = 0.9

    static func plan(_ input: LayoutPageInput, raster: PixelRaster?) -> LayoutPlan {
        let lines = Dictionary(input.lines.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var claimed = Set<String>()
        var items: [LayoutItem] = []
        for chain in chains(of: input.blocks) {
            let item = planItem(chain: chain, lines: lines, input: input, raster: raster, claimed: &claimed)
            items.append(item)
        }
        let untouched = input.lines.filter { !claimed.contains($0.id) }.map(\.bounds)
        return LayoutPlan(pageNumber: input.pageNumber, box: input.box, items: items, untouchedBounds: untouched)
    }

    /// Blocks in reading order, with each run of `continuesNext` blocks gathered into one chain.
    static func chains(of blocks: [LayoutBlock]) -> [[LayoutBlock]] {
        var result: [[LayoutBlock]] = []
        var current: [LayoutBlock] = []
        for block in blocks {
            current.append(block)
            if !block.continuesNext { result.append(current); current = [] }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    private static func planItem(chain: [LayoutBlock], lines: [String: LayoutLine], input: LayoutPageInput,
                                 raster: PixelRaster?, claimed: inout Set<String>) -> LayoutItem {
        let head = chain[0]
        // Lines per block, unknown ids dropped; a line belongs to the first block that names it.
        var perBlock: [[LayoutLine]] = []
        for block in chain {
            var taken: [LayoutLine] = []
            for id in block.lineIDs {
                guard let line = lines[id], !claimed.contains(id) else { continue }
                claimed.insert(id)
                taken.append(line)
            }
            perBlock.append(taken)
        }
        let all = perBlock.flatMap { $0 }
        let source = all.map(\.text).joined(separator: " ")
        let originalSize = median(all.map(\.size)) ?? 0
        let minimum = max(originalSize * head.role.minimumScale, head.role.minimumPoints)

        func kept(_ reason: LayoutKeepReason) -> LayoutItem {
            LayoutItem(id: head.id, blockIDs: chain.map(\.id), role: head.role, status: .kept(reason), source: source,
                       translation: nil, covers: [], coverColors: [], frames: [], style: nil, usedHeights: [],
                       lineBounds: all.map(\.bounds), originalSize: originalSize, minimumSize: minimum)
        }

        if all.isEmpty { return kept(.unknownLines) }
        if !head.translate || chain.contains(where: { !$0.translate }) { return kept(.notTranslatable) }
        if all.contains(where: { $0.text.count >= 4 && $0.bounds.height > 2 * $0.bounds.width }) { return kept(.sidewaysText) }
        guard let translation = input.translations[head.id]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !translation.isEmpty, translation != source else { return kept(.missingTranslation) }

        // Covers: one per line, in the colour just outside it. A busy background (photo, gradient) means no cover.
        var covers: [CGRect] = [], colors: [LayoutColor] = []
        for line in all {
            let rect = line.bounds.insetBy(dx: -coverInsetX, dy: -coverInsetY).intersection(input.box)
            guard !rect.isNull, !rect.isEmpty else { return kept(.unknownLines) }
            if let raster {
                let background = raster.background(around: rect)
                if background.dominance < flatBackgroundShare { return kept(.busyBackground) }
                colors.append(background.color)
            } else {
                colors.append(LayoutColor(red: 1, green: 1, blue: 1))
            }
            covers.append(rect)
        }

        let frames = perBlock.filter { !$0.isEmpty }.map { group in group.dropFirst().reduce(group[0].bounds) { $0.union($1.bounds) } }
        let last = all.last!
        let base = LayoutTextStyle(serif: head.serif, bold: head.bold, size: originalSize, lineHeight: originalSize * 1.3,
                                   color: majorityColor(all), trailingMark: last.trailingMark, trailingMarkColor: last.trailingMarkColor)
        guard let fit = LayoutTypesetter.fit(text: translation, rects: frames, base: base, start: originalSize, floor: minimum) else {
            return kept(.belowMinimumSize)
        }
        return LayoutItem(id: head.id, blockIDs: chain.map(\.id), role: head.role, status: .drawn, source: source,
                          translation: translation, covers: covers, coverColors: colors, frames: frames, style: fit.style,
                          usedHeights: fit.usedHeights, lineBounds: all.map(\.bounds), originalSize: originalSize, minimumSize: minimum)
    }

    private static func median(_ values: [CGFloat]) -> CGFloat? {
        guard !values.isEmpty else { return nil }
        return values.sorted()[(values.count - 1) / 2]
    }

    private static func majorityColor(_ lines: [LayoutLine]) -> LayoutColor {
        var votes: [String: (LayoutColor, Int)] = [:]
        for line in lines { votes[line.color.key, default: (line.color, 0)].1 += line.text.count }
        return votes.values.max { $0.1 < $1.1 }?.0 ?? .nearBlack
    }
}
