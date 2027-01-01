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

    /// The analysis sometimes makes one block of the end of a column and the start of the next. One frame around both would
    /// lie over other text, and the self-check would give the paragraph up. Such a block is cut where its lines move up
    /// into a column to the right; the parts stay one paragraph (`continuesNext`).
    static func separatingColumns(_ blocks: [LayoutBlock], lines: [String: LayoutLine]) -> [LayoutBlock] {
        var result: [LayoutBlock] = []
        for block in blocks {
            var groups: [[String]] = []
            var previous: CGRect?
            for id in block.lineIDs {
                let bounds = lines[id]?.bounds
                if let bounds, let above = previous, bounds.minX > above.maxX - 2, bounds.midY > above.midY {
                    groups.append([id])
                } else if groups.isEmpty {
                    groups.append([id])
                } else {
                    groups[groups.count - 1].append(id)
                }
                previous = bounds ?? previous
            }
            guard block.role.isRunningText, groups.count > 1 else { result.append(block); continue }
            for (index, ids) in groups.enumerated() {
                var part = block
                if index > 0 { part.id = "\(block.id).c\(index)" }
                part.lineIDs = ids
                part.continuesNext = index < groups.count - 1 || block.continuesNext
                result.append(part)
            }
        }
        return result
    }

    /// A chart's labels come out of the analysis as one block when they are listed one under the other (the names along an axis).
    /// Set as one paragraph they end up bunched in one frame instead of each beside its bar. Where lines of a chart-label block
    /// are further apart than a wrapped line would be (a pitch of 1.6 line heights or more), the block is cut there: each group is
    /// its own block, translated and placed by itself. A label that wraps over two lines stays whole.
    static func separatingChartLabels(_ blocks: [LayoutBlock], lines: [String: LayoutLine]) -> [LayoutBlock] {
        var result: [LayoutBlock] = []
        for block in blocks {
            guard block.role == .chartLabel, block.lineIDs.count > 1 else { result.append(block); continue }
            let known = block.lineIDs.compactMap { id in lines[id].map { (id, $0) } }
            guard known.count == block.lineIDs.count else { result.append(block); continue }
            let ordered = known.sorted { $0.1.bounds.maxY > $1.1.bounds.maxY }
            var groups: [[String]] = [[ordered[0].0]]
            for (previous, current) in zip(ordered, ordered.dropFirst()) {
                let height = max(previous.1.bounds.height, current.1.bounds.height)
                let gap = previous.1.bounds.minY - current.1.bounds.maxY
                if gap >= 0.6 * height { groups.append([current.0]) } else { groups[groups.count - 1].append(current.0) }
            }
            guard groups.count > 1 else { result.append(block); continue }
            for (index, ids) in groups.enumerated() {
                var part = block
                part.id = "\(block.id).\(index + 1)"
                part.lineIDs = ids
                part.continuesNext = false
                result.append(part)
            }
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

        var frames = perBlock.filter { !$0.isEmpty }.map { group in group.dropFirst().reduce(group[0].bounds) { $0.union($1.bounds) } }
        let last = all.last!
        let base = LayoutTextStyle(serif: fontKnown(all.map(\.fontSerif)) ?? head.serif, bold: fontKnown(all.map(\.fontBold)) ?? head.bold, size: originalSize, lineHeight: originalSize * 1.3,
                                   color: majorityColor(all), trailingMark: last.trailingMark, trailingMarkColor: last.trailingMarkColor)
        var fitted = LayoutTypesetter.fit(text: translation, rects: frames, base: base, start: originalSize, floor: minimum,
                                          spread: head.role.isRunningText)
        // Small text in a chart: a translation that does not fit, or only at a much smaller size, may run on into empty space
        // to the right of its box (nothing else there, the same plain background).
        if head.role.isChartText, fitted == nil || fitted!.style.size < originalSize * 0.9 {
            let wider = expandedRight(frames, excluding: Set(all.map(\.id)), input: input, raster: raster, background: colors.first)
            if wider != frames, let again = LayoutTypesetter.fit(text: translation, rects: wider, base: base, start: originalSize, floor: minimum),
               fitted == nil || again.style.size > fitted!.style.size {
                fitted = again
                frames = wider
            }
        }
        guard let fit = fitted else { return kept(.belowMinimumSize) }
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

    /// The frames widened to the right, each as far as (at most 150% of its width, 4 pt from the page edge) nothing else is in
    /// the way: no other line of the page, and, when the page picture is known, only the plain colour of the cover.
    static func expandedRight(_ frames: [CGRect], excluding own: Set<String>, input: LayoutPageInput, raster: PixelRaster?,
                              background: LayoutColor?) -> [CGRect] {
        frames.map { frame in
            var limit = min(frame.maxX + frame.width * 1.5, input.box.maxX - 4)
            for other in input.lines where !own.contains(other.id) {
                let rows = other.bounds.minY < frame.maxY && other.bounds.maxY > frame.minY
                if rows, other.bounds.maxX > frame.maxX - 0.5, other.bounds.minX < limit { limit = max(frame.maxX, other.bounds.minX - 2) }
            }
            guard limit - frame.maxX > 2 else { return frame }
            var wider = frame
            wider.size.width = limit - frame.minX
            if let raster, let background {
                let strip = CGRect(x: frame.maxX, y: frame.minY, width: limit - frame.maxX, height: frame.height)
                let ring = raster.background(around: strip)
                let near = abs(ring.color.red - background.red) < 0.03 && abs(ring.color.green - background.green) < 0.03
                    && abs(ring.color.blue - background.blue) < 0.03
                if ring.dominance < 0.95 || !near { return frame }
            }
            return wider
        }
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
