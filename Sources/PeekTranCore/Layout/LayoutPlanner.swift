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
        for chain in chains(of: input.blocks, lines: lines) {
            let item = planItem(chain: chain, lines: lines, input: input, raster: raster, claimed: &claimed)
            items.append(item)
        }
        let untouched = input.lines.filter { !claimed.contains($0.id) }.map(\.bounds)
        return LayoutPlan(pageNumber: input.pageNumber, box: input.box, items: items, untouchedBounds: untouched)
    }

    /// Blocks in reading order; a block that continues in the next column (`continuesNext`) is gathered with the
    /// paragraph it continues into. That is the next *running text* block after it: a chart title, a running head, a page
    /// number or a printer's code that sits between the two halves (the model lists blocks in reading order, and a figure
    /// or a head can come between columns) is skipped over and stays a block of its own, where it is in the list.
    /// Only running text continues; a `continuesNext` on a headline or a chart label is ignored.
    ///
    /// With `lines`, a candidate must also look like the same paragraph: a type size within 15% of the paragraph it continues,
    /// and not bold where the other is not (when the PDF's fonts say so). A photo caption or a pull quote that the model
    /// labelled as body text is set in a different size, so it is skipped and is not glued onto the paragraph before it.
    static func chains(of blocks: [LayoutBlock], lines: [String: LayoutLine] = [:]) -> [[LayoutBlock]] {
        var result: [[LayoutBlock]] = []
        var used = Set<Int>()
        for index in blocks.indices where !used.contains(index) {
            used.insert(index)
            var chain = [blocks[index]]
            var current = index
            while blocks[current].continuesNext, blocks[current].role.isRunningText {
                guard let next = ((current + 1)..<blocks.count).first(where: {
                    !used.contains($0) && blocks[$0].role.isRunningText && sameParagraphLook(blocks[current], blocks[$0], lines)
                }) else { break }
                used.insert(next)
                chain.append(blocks[next])
                current = next
            }
            result.append(chain)
        }
        return result
    }

    /// Whether two running-text blocks are set alike enough to be two halves of one paragraph. Unknown lines: assumed alike.
    static func sameParagraphLook(_ a: LayoutBlock, _ b: LayoutBlock, _ lines: [String: LayoutLine]) -> Bool {
        let first = a.lineIDs.compactMap { lines[$0] }, second = b.lineIDs.compactMap { lines[$0] }
        guard let sizeA = median(first.map(\.size)), let sizeB = median(second.map(\.size)), sizeA > 0, sizeB > 0 else { return true }
        let ratio = sizeA / sizeB
        if ratio < 0.85 || ratio > 1 / 0.85 { return false }
        if let boldA = fontKnown(first.map(\.fontBold)), let boldB = fontKnown(second.map(\.fontBold)), boldA != boldB { return false }
        return true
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
        let base = LayoutTextStyle(serif: fontKnown(all.map(\.fontSerif)) ?? head.serif, bold: fontKnown(all.map(\.fontBold)) ?? head.bold, size: originalSize, lineHeight: originalSize * 1.3,
                                   color: majorityColor(all), trailingMark: last.trailingMark, trailingMarkColor: last.trailingMarkColor)
        guard let fit = LayoutTypesetter.fit(text: translation, rects: frames, base: base, start: originalSize, floor: minimum) else {
            return kept(.belowMinimumSize)
        }
        return LayoutItem(id: head.id, blockIDs: chain.map(\.id), role: head.role, status: .drawn, source: source,
                          translation: translation, covers: covers, coverColors: colors, frames: frames, style: fit.style,
                          usedHeights: fit.usedHeights, lineBounds: all.map(\.bounds), originalSize: originalSize, minimumSize: minimum)
    }

    /// The PDF's own answer when it is known for at least half of the lines (the majority of those); otherwise nil.
    static func fontKnown(_ values: [Bool?]) -> Bool? {
        let known = values.compactMap { $0 }
        guard !known.isEmpty, known.count * 2 >= values.count else { return nil }
        return known.filter { $0 }.count * 2 > known.count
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
