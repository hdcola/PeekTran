import CoreGraphics
import Foundation
import PDFKit

/// What the fonts of a page say about its text. PDFKit reports "Helvetica" for nearly every line whatever the font, so the
/// weight and the serif/sans kind of a line are read from the content stream: each text-showing operator is followed with the
/// font it was set in (`Tf`) and the place it starts (text matrix x current transformation matrix). Fonts drawn inside
/// form XObjects are not followed; a line without a match has no font information, and the page analysis's guess stands.
enum PDFFontProbe {
    struct Traits: Equatable {
        var name: String
        var serif: Bool?
        var bold: Bool
    }

    struct Run {
        /// Where the text starts, in page space.
        var origin: CGPoint
        /// Rough extent to the right, from the number of characters and the size.
        var width: CGFloat
        var size: CGFloat
        var characters: Int
        var traits: Traits
    }

    static func runs(of page: PDFPage) -> [Run] {
        guard let cgPage = page.pageRef else { return [] }
        let stream = CGPDFContentStreamCreateWithPage(cgPage)
        let probe = State(stream: stream)
        let table = CGPDFOperatorTableCreate()!
        func on(_ name: String, _ callback: @escaping CGPDFOperatorCallback) { CGPDFOperatorTableSetCallback(table, name, callback) }
        on("q") { _, info in PDFFontProbe.stateOf(info).push() }
        on("Q") { _, info in PDFFontProbe.stateOf(info).pop() }
        on("cm") { scanner, info in if let m = PDFFontProbe.matrix(scanner) { let s = PDFFontProbe.stateOf(info); s.ctm = m.concatenating(s.ctm) } }
        on("BT") { _, info in let s = PDFFontProbe.stateOf(info); s.tm = .identity; s.tlm = .identity }
        on("Tm") { scanner, info in if let m = PDFFontProbe.matrix(scanner) { let s = PDFFontProbe.stateOf(info); s.tm = m; s.tlm = m } }
        on("Td") { scanner, info in PDFFontProbe.move(scanner, info, setLeading: false) }
        on("TD") { scanner, info in PDFFontProbe.move(scanner, info, setLeading: true) }
        on("TL") { scanner, info in var v: CGPDFReal = 0; if CGPDFScannerPopNumber(scanner, &v) { PDFFontProbe.stateOf(info).leading = v } }
        on("T*") { _, info in let s = PDFFontProbe.stateOf(info); s.nextLine() }
        on("Tf") { scanner, info in
            var size: CGPDFReal = 0
            var name: UnsafePointer<CChar>?
            guard CGPDFScannerPopNumber(scanner, &size), CGPDFScannerPopName(scanner, &name), let name else { return }
            PDFFontProbe.stateOf(info).setFont(resource: String(cString: name), size: size)
        }
        on("Tj") { scanner, info in
            var string: CGPDFStringRef?
            if CGPDFScannerPopString(scanner, &string), let string { PDFFontProbe.stateOf(info).show(characters: CGPDFStringGetLength(string)) }
        }
        on("'") { scanner, info in
            var string: CGPDFStringRef?
            if CGPDFScannerPopString(scanner, &string), let string { let s = PDFFontProbe.stateOf(info); s.nextLine(); s.show(characters: CGPDFStringGetLength(string)) }
        }
        on("\"") { scanner, info in
            var string: CGPDFStringRef?
            if CGPDFScannerPopString(scanner, &string), let string { let s = PDFFontProbe.stateOf(info); s.nextLine(); s.show(characters: CGPDFStringGetLength(string)) }
        }
        on("TJ") { scanner, info in
            var array: CGPDFArrayRef?
            guard CGPDFScannerPopArray(scanner, &array), let array else { return }
            var characters = 0
            for index in 0..<CGPDFArrayGetCount(array) {
                var string: CGPDFStringRef?
                if CGPDFArrayGetString(array, index, &string), let string { characters += CGPDFStringGetLength(string) }
            }
            PDFFontProbe.stateOf(info).show(characters: characters)
        }
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(probe).toOpaque())
        CGPDFScannerScan(scanner)
        CGPDFScannerRelease(scanner)
        CGPDFContentStreamRelease(stream)
        return probe.runs
    }

    /// The font information of a line: the fonts of the runs that lie on it, weighted by their characters.
    static func traits(for bounds: CGRect, in runs: [Run]) -> (serif: Bool?, bold: Bool?) {
        let area = bounds.insetBy(dx: -2, dy: -2)
        var serif = 0, sans = 0, bold = 0, regular = 0
        for run in runs where run.characters > 0 {
            // the start of a run and where it ends (roughly) both have to be on the line's rows, the start inside its length
            guard area.minY <= run.origin.y + run.size * 0.3, run.origin.y <= area.maxY, run.origin.x >= area.minX, run.origin.x <= area.maxX else { continue }
            if let isSerif = run.traits.serif { if isSerif { serif += run.characters } else { sans += run.characters } }
            if run.traits.bold { bold += run.characters } else { regular += run.characters }
        }
        return (serif + sans == 0 ? nil : serif > sans, bold + regular == 0 ? nil : bold > regular)
    }

    // MARK: - Fonts

    static func traits(name rawName: String, flags: Int?, weight: Int?) -> Traits {
        var name = rawName
        if name.count > 7, name[name.index(name.startIndex, offsetBy: 6)] == "+" { name = String(name.dropFirst(7)) }
        let lower = name.lowercased()
        let boldWords = ["bold", "black", "heavy", "semibold", "demi", "extrabold", "ultra"]
        let bold = boldWords.contains { lower.contains($0) } || (weight ?? 0) >= 600 || ((flags ?? 0) & 0x40000) != 0
        let sansWords = ["sans", "grotesk", "grotesque", "helvet", "arial", "gothic", "futura", "verdana", "calibri", "roboto", "gill", "frutiger", "univers", "avenir", "segoe"]
        let serifWords = ["serif", "times", "georgia", "garamond", "caslon", "minion", "baskerville", "bodoni", "palatino", "cambria", "roman", "century", "didot", "song", "ming", "mincho", "utopia", "charter", "sabon", "milo", "economist"]
        var serif: Bool?
        if sansWords.contains(where: { lower.contains($0) }) { serif = false }
        else if serifWords.contains(where: { lower.contains($0) }) { serif = true }
        else if let flags { serif = (flags & 0x2) != 0 }
        return Traits(name: name, serif: serif, bold: bold)
    }

    private static func stateOf(_ info: UnsafeMutableRawPointer?) -> State { Unmanaged<State>.fromOpaque(info!).takeUnretainedValue() }

    private static func matrix(_ scanner: CGPDFScannerRef) -> CGAffineTransform? {
        var v = [CGPDFReal](repeating: 0, count: 6)
        for index in stride(from: 5, through: 0, by: -1) { guard CGPDFScannerPopNumber(scanner, &v[index]) else { return nil } }
        return CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])
    }

    private static func move(_ scanner: CGPDFScannerRef, _ info: UnsafeMutableRawPointer?, setLeading: Bool) {
        var ty: CGPDFReal = 0, tx: CGPDFReal = 0
        guard CGPDFScannerPopNumber(scanner, &ty), CGPDFScannerPopNumber(scanner, &tx) else { return }
        let s = PDFFontProbe.stateOf(info)
        if setLeading { s.leading = -ty }
        s.tlm = CGAffineTransform(translationX: tx, y: ty).concatenating(s.tlm)
        s.tm = s.tlm
    }

    private final class State {
        let stream: CGPDFContentStreamRef
        var ctm = CGAffineTransform.identity
        var tm = CGAffineTransform.identity, tlm = CGAffineTransform.identity
        var leading: CGFloat = 0
        var size: CGFloat = 10
        var traits: Traits?
        var stack: [(CGAffineTransform, CGFloat, CGFloat, Traits?)] = []
        var cache: [String: Traits?] = [:]
        var runs: [Run] = []

        init(stream: CGPDFContentStreamRef) { self.stream = stream }

        func push() { stack.append((ctm, leading, size, traits)) }
        func pop() { if let top = stack.popLast() { (ctm, leading, size, traits) = top } }
        func nextLine() { tlm = CGAffineTransform(translationX: 0, y: -leading).concatenating(tlm); tm = tlm }

        func setFont(resource: String, size: CGFloat) {
            self.size = size
            if let known = cache[resource] { traits = known; return }
            let found = Self.lookup(stream, resource)
            cache[resource] = found
            traits = found
        }

        func show(characters: Int) {
            guard let traits, characters > 0 else { return }
            let full = tm.concatenating(ctm)
            let scale = abs(full.d) > 0 ? abs(full.d) : abs(full.b)
            let effective = size * max(scale, 0.0001)
            runs.append(Run(origin: CGPoint(x: full.tx, y: full.ty), width: CGFloat(characters) * effective * 0.5, size: effective, characters: characters, traits: traits))
            tm = CGAffineTransform(translationX: CGFloat(characters) * size * 0.5, y: 0).concatenating(tm)
        }

        static func lookup(_ stream: CGPDFContentStreamRef, _ name: String) -> Traits? {
            guard let object = CGPDFContentStreamGetResource(stream, "Font", name) else { return nil }
            var font: CGPDFDictionaryRef?
            guard CGPDFObjectGetValue(object, .dictionary, &font), var dictionary = font else { return nil }
            var baseName: UnsafePointer<CChar>?
            _ = CGPDFDictionaryGetName(dictionary, "BaseFont", &baseName)
            // a composite font keeps its descriptor in the descendant
            var descendants: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(dictionary, "DescendantFonts", &descendants), let descendants, CGPDFArrayGetCount(descendants) > 0 {
                var child: CGPDFDictionaryRef?
                if CGPDFArrayGetDictionary(descendants, 0, &child), let child { dictionary = child }
            }
            var descriptor: CGPDFDictionaryRef?
            var flags: CGPDFInteger = 0, weight: CGPDFInteger = 0
            var hasFlags = false, hasWeight = false
            if CGPDFDictionaryGetDictionary(dictionary, "FontDescriptor", &descriptor), let descriptor {
                hasFlags = CGPDFDictionaryGetInteger(descriptor, "Flags", &flags)
                hasWeight = CGPDFDictionaryGetInteger(descriptor, "FontWeight", &weight)
            }
            guard let baseName else { return nil }
            return PDFFontProbe.traits(name: String(cString: baseName), flags: hasFlags ? Int(flags) : nil, weight: hasWeight ? Int(weight) : nil)
        }
    }
}
