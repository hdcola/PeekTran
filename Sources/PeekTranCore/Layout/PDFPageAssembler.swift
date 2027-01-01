import CoreGraphics
import Foundation
import zlib

/// Writes a PDF from pages of other PDFs by copying their objects (content, fonts, pictures, annotations), not by drawing them
/// again. A page copied this way keeps its text exactly. Drawing it into a new PDF context does not: Quartz writes a new
/// text map for every font, and for some subset fonts (an OpenType font whose `cmap` lists the raw character codes beside the
/// real characters) the map points at those codes, so the page looks right but searching and copying give control characters.
/// PDFKit does the same as soon as a page is added or removed. Neither framework offers a lossless copy, hence this one.
///
/// Streams are written with the Flate filter (JPEG and JPEG 2000 data stay as they are); everything else is written as read.
/// The document's outline, tags and form dictionary are not carried over.
enum PDFPageAssembler {
    struct Page {
        /// Where the page comes from, and its number there (1-based).
        var document: CGPDFDocument
        var number: Int
        /// The same page in other documents: a link to one of these in a copied object points at this page.
        var aliases: [CGPDFPage] = []
        var keepAnnotations = true
    }

    struct Counts: Equatable {
        var copied = 0
        var dropped = 0
    }

    /// `catalogSource` gives the optional content (layer) settings. Returns the annotation counts of each page.
    @discardableResult
    static func write(_ pages: [Page], catalogSource: CGPDFDocument, to url: URL) throws -> [Counts] {
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw LayoutRenderError.cannotCreateOutput
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var writer = Writer(handle: handle)
        return try writer.write(pages, catalogSource: catalogSource)
    }

    private struct Writer {
        let handle: FileHandle
        private var buffer = Data()
        private var position = 0
        private var offsets: [Int: Int] = [:]
        private var nextNumber = 3
        /// Dictionaries and streams already given a number. A page left out, and the page tree, are `nil`: written as `null`.
        private var numbers: [Int: Int] = [:]
        private var pending: [(number: Int, object: Object, document: CGPDFDocument)] = []
        private var destinations: [ObjectIdentifier: [String: CGPDFArrayRef]] = [:]

        private enum Object {
            case dictionary(CGPDFDictionaryRef)
            case stream(CGPDFStreamRef)
        }

        init(handle: FileHandle) { self.handle = handle }

        mutating func write(_ pages: [Page], catalogSource: CGPDFDocument) throws -> [Counts] {
            var dictionaries: [CGPDFDictionaryRef] = []
            var pageNumbers: [Int] = []
            for page in pages {
                guard let dictionary = page.document.page(at: page.number)?.dictionary else { throw LayoutRenderError.cannotCreateOutput }
                let number = newNumber()
                numbers[Self.identity(dictionary)] = number
                for alias in page.aliases { if let other = alias.dictionary { numbers[Self.identity(other)] = number } }
                dictionaries.append(dictionary)
                pageNumbers.append(number)
            }

            put("%PDF-1.7\n%\u{E2}\u{E3}\u{CF}\u{D3}\n")
            var catalog = "<< /Type /Catalog /Pages 2 0 R"
            var layers: CGPDFObjectRef?
            if let root = catalogSource.catalog, CGPDFDictionaryGetObject(root, "OCProperties", &layers), let layers {
                catalog += " /OCProperties " + value(layers, document: catalogSource)
            }
            try begin(1); put(catalog + " >>\nendobj\n")
            try begin(2); put("<< /Type /Pages /Count \(pages.count) /Kids [\(pageNumbers.map { "\($0) 0 R" }.joined(separator: " "))] >>\nendobj\n")

            var counts: [Counts] = []
            for (index, page) in pages.enumerated() {
                try autoreleasepool {
                    let (body, count) = pageBody(dictionaries[index], page: page)
                    counts.append(count)
                    try begin(pageNumbers[index]); put(body + "\nendobj\n")
                    try drain()
                }
            }
            try drain()

            let table = position + buffer.count
            put("xref\n0 \(nextNumber)\n0000000000 65535 f \n")
            for number in 1..<nextNumber { put(String(format: "%010d 00000 n \n", offsets[number] ?? 0)) }
            put("trailer\n<< /Size \(nextNumber) /Root 1 0 R >>\nstartxref\n\(table)\n%%EOF\n")
            try flush()
            return counts
        }

        // MARK: Pages

        private mutating func pageBody(_ dictionary: CGPDFDictionaryRef, page: Page) -> (String, Counts) {
            var entries = Self.entries(dictionary)
            for key in ["Parent", "StructParents", "B", "Annots"] { entries[key] = nil }
            // What the page tree would have handed down.
            for key in ["Resources", "MediaBox", "CropBox", "Rotate"] where entries[key] == nil {
                var node = dictionary
                var parent: CGPDFDictionaryRef?
                var depth = 0
                while depth < 64, CGPDFDictionaryGetDictionary(node, "Parent", &parent), let up = parent {
                    var object: CGPDFObjectRef?
                    if CGPDFDictionaryGetObject(up, key, &object), let object { entries[key] = object; break }
                    node = up; depth += 1
                }
            }
            var body = "<< /Parent 2 0 R"
            for (key, object) in entries.sorted(by: { $0.key < $1.key }) {
                body += " /\(Self.escaped(key)) \(value(object, document: page.document))"
            }

            var counts = Counts()
            var annotations: CGPDFArrayRef?
            if page.keepAnnotations, CGPDFDictionaryGetArray(dictionary, "Annots", &annotations), let annotations {
                var kept: [String] = []
                for index in 0..<CGPDFArrayGetCount(annotations) {
                    var annotation: CGPDFDictionaryRef?
                    guard CGPDFArrayGetDictionary(annotations, index, &annotation), let annotation else { continue }
                    let type = Self.name(annotation, "Subtype")
                    if type == "Link", leadsOut(annotation, document: page.document) { counts.dropped += 1; continue }
                    if type != "Popup" { counts.copied += 1 }
                    kept.append(reference(.dictionary(annotation), key: Self.identity(annotation), document: page.document))
                }
                if !kept.isEmpty { body += " /Annots [\(kept.joined(separator: " "))]" }
            }
            return (body + " >>", counts)
        }

        /// A link to a page that is not written.
        private mutating func leadsOut(_ annotation: CGPDFDictionaryRef, document: CGPDFDocument) -> Bool {
            var target: CGPDFObjectRef?
            var action: CGPDFDictionaryRef?
            if !CGPDFDictionaryGetObject(annotation, "Dest", &target) {
                guard CGPDFDictionaryGetDictionary(annotation, "A", &action), let action, Self.name(action, "S") == "GoTo",
                      CGPDFDictionaryGetObject(action, "D", &target) else { return false }
            }
            guard let target else { return false }
            var array: CGPDFArrayRef?
            if !CGPDFObjectGetValue(target, .array, &array) { array = named(target, document: document) }
            var first: CGPDFDictionaryRef?
            guard let array, CGPDFArrayGetDictionary(array, 0, &first), let first else { return true }
            return numbers[Self.identity(first)] == nil
        }

        // MARK: Objects

        private mutating func newNumber() -> Int {
            defer { nextNumber += 1 }
            return nextNumber
        }

        private mutating func reference(_ object: Object, key: Int, document: CGPDFDocument) -> String {
            if let number = numbers[key] { return "\(number) 0 R" }
            let number = newNumber()
            numbers[key] = number
            pending.append((number, object, document))
            return "\(number) 0 R"
        }

        private mutating func value(_ object: CGPDFObjectRef, document: CGPDFDocument, depth: Int = 0) -> String {
            switch CGPDFObjectGetType(object) {
            case .boolean:
                var flag: CGPDFBoolean = 0
                CGPDFObjectGetValue(object, .boolean, &flag)
                return flag == 0 ? "false" : "true"
            case .integer:
                var number: CGPDFInteger = 0
                CGPDFObjectGetValue(object, .integer, &number)
                return String(number)
            case .real:
                var number: CGPDFReal = 0
                CGPDFObjectGetValue(object, .real, &number)
                return Self.real(number)
            case .name:
                var name: UnsafePointer<CChar>?
                guard CGPDFObjectGetValue(object, .name, &name), let name else { return "null" }
                return "/" + Self.escaped(String(cString: name))
            case .string:
                var string: CGPDFStringRef?
                guard CGPDFObjectGetValue(object, .string, &string), let string, let bytes = CGPDFStringGetBytePtr(string) else { return "<>" }
                return "<" + UnsafeBufferPointer(start: bytes, count: CGPDFStringGetLength(string)).map { String(format: "%02X", $0) }.joined() + ">"
            case .array:
                var array: CGPDFArrayRef?
                guard depth < 64, CGPDFObjectGetValue(object, .array, &array), let array else { return "null" }
                var parts: [String] = []
                for index in 0..<CGPDFArrayGetCount(array) {
                    var element: CGPDFObjectRef?
                    if CGPDFArrayGetObject(array, index, &element), let element {
                        parts.append(value(element, document: document, depth: depth + 1))
                    } else {
                        parts.append("null")
                    }
                }
                return "[" + parts.joined(separator: " ") + "]"
            case .dictionary:
                var dictionary: CGPDFDictionaryRef?
                guard CGPDFObjectGetValue(object, .dictionary, &dictionary), let dictionary else { return "null" }
                if numbers[Self.identity(dictionary)] == nil, ["Page", "Pages"].contains(Self.name(dictionary, "Type")) { return "null" }
                return reference(.dictionary(dictionary), key: Self.identity(dictionary), document: document)
            case .stream:
                var stream: CGPDFStreamRef?
                guard CGPDFObjectGetValue(object, .stream, &stream), let stream else { return "null" }
                return reference(.stream(stream), key: Self.identity(stream), document: document)
            default:
                return "null"
            }
        }

        /// A dictionary's entries as text. A destination given by name is written out, because the names are not carried over.
        private mutating func body(of dictionary: CGPDFDictionaryRef, document: CGPDFDocument, without: Set<String> = []) -> String {
            let isGoTo = Self.name(dictionary, "S") == "GoTo", isLink = Self.name(dictionary, "Subtype") == "Link"
            var text = ""
            for (key, object) in Self.entries(dictionary).sorted(by: { $0.key < $1.key }) where !without.contains(key) {
                let type = CGPDFObjectGetType(object)
                if (isLink && key == "Dest") || (isGoTo && key == "D"), type == .name || type == .string {
                    var parts: [String] = []
                    if let array = named(object, document: document) {
                        for index in 0..<CGPDFArrayGetCount(array) {
                            var element: CGPDFObjectRef?
                            if CGPDFArrayGetObject(array, index, &element), let element { parts.append(value(element, document: document)) }
                            else { parts.append("null") }
                        }
                    }
                    text += " /\(key) \(parts.isEmpty ? "null" : "[" + parts.joined(separator: " ") + "]")"
                } else {
                    text += " /\(Self.escaped(key)) \(value(object, document: document))"
                }
            }
            return text
        }

        private mutating func drain() throws {
            while let next = pending.popLast() {
                try autoreleasepool {
                    try begin(next.number)
                    switch next.object {
                    case .dictionary(let dictionary):
                        put("<<" + body(of: dictionary, document: next.document) + " >>\nendobj\n")
                    case .stream(let stream):
                        try put(stream: stream, document: next.document)
                    }
                    if buffer.count > 1 << 20 { try flush() }
                }
            }
        }

        private mutating func put(stream: CGPDFStreamRef, document: CGPDFDocument) throws {
            var format = CGPDFDataFormat.raw
            guard let dictionary = CGPDFStreamGetDictionary(stream), let copied = CGPDFStreamCopyData(stream, &format) else {
                throw LayoutRenderError.cannotCreateOutput
            }
            var data = copied as Data
            var filter = ""
            switch format {
            case .jpegEncoded: filter = " /Filter /DCTDecode"
            case .JPEG2000: filter = " /Filter /JPXDecode"
            default:
                data = try Self.deflate(data)
                filter = " /Filter /FlateDecode"
            }
            // The parameters of the JPEG filter, which is the last one, still apply to the data left as it was.
            if format == .jpegEncoded {
                var parameters: CGPDFDictionaryRef?
                var list: CGPDFArrayRef?
                if CGPDFDictionaryGetArray(dictionary, "DecodeParms", &list), let list, CGPDFArrayGetCount(list) > 0 {
                    _ = CGPDFArrayGetDictionary(list, CGPDFArrayGetCount(list) - 1, &parameters)
                } else {
                    _ = CGPDFDictionaryGetDictionary(dictionary, "DecodeParms", &parameters)
                }
                if let parameters { filter += " /DecodeParms <<" + body(of: parameters, document: document) + " >>" }
            }
            let rest = body(of: dictionary, document: document,
                            without: ["Length", "Filter", "DecodeParms", "DL", "F", "FFilter", "FDecodeParms"])
            put("<<\(rest)\(filter) /Length \(data.count) >>\nstream\n")
            buffer.append(data)
            put("\nendstream\nendobj\n")
        }

        // MARK: Named destinations

        private mutating func named(_ object: CGPDFObjectRef, document: CGPDFDocument) -> CGPDFArrayRef? {
            var name: UnsafePointer<CChar>?
            var string: CGPDFStringRef?
            let key: String
            if CGPDFObjectGetValue(object, .name, &name), let name {
                key = String(cString: name)
            } else if CGPDFObjectGetValue(object, .string, &string), let string, let text = CGPDFStringCopyTextString(string) {
                key = text as String
            } else {
                return nil
            }
            let id = ObjectIdentifier(document)
            if destinations[id] == nil { destinations[id] = Self.destinations(of: document) }
            return destinations[id]?[key]
        }

        private static func destinations(of document: CGPDFDocument) -> [String: CGPDFArrayRef] {
            var found: [String: CGPDFArrayRef] = [:]
            func add(_ key: String, _ object: CGPDFObjectRef) {
                var array: CGPDFArrayRef?
                var dictionary: CGPDFDictionaryRef?
                if CGPDFObjectGetValue(object, .array, &array), let array { found[key] = array }
                else if CGPDFObjectGetValue(object, .dictionary, &dictionary), let dictionary,
                        CGPDFDictionaryGetArray(dictionary, "D", &array), let array { found[key] = array }
            }
            func walk(_ node: CGPDFDictionaryRef, _ depth: Int) {
                var names: CGPDFArrayRef?
                if CGPDFDictionaryGetArray(node, "Names", &names), let names {
                    for index in stride(from: 0, to: CGPDFArrayGetCount(names) - 1, by: 2) {
                        var string: CGPDFStringRef?
                        var object: CGPDFObjectRef?
                        if CGPDFArrayGetString(names, index, &string), let string, let text = CGPDFStringCopyTextString(string),
                           CGPDFArrayGetObject(names, index + 1, &object), let object { add(text as String, object) }
                    }
                }
                var kids: CGPDFArrayRef?
                if depth < 64, CGPDFDictionaryGetArray(node, "Kids", &kids), let kids {
                    for index in 0..<CGPDFArrayGetCount(kids) {
                        var kid: CGPDFDictionaryRef?
                        if CGPDFArrayGetDictionary(kids, index, &kid), let kid { walk(kid, depth + 1) }
                    }
                }
            }
            guard let catalog = document.catalog else { return found }
            var old: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(catalog, "Dests", &old), let old {
                for (key, object) in entries(old) { add(key, object) }
            }
            var names: CGPDFDictionaryRef?, tree: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(catalog, "Names", &names), let names,
               CGPDFDictionaryGetDictionary(names, "Dests", &tree), let tree { walk(tree, 0) }
            return found
        }

        // MARK: Bytes

        /// Core Graphics hands out the same reference for the same object of a document.
        private static func identity<Reference>(_ reference: Reference) -> Int { unsafeBitCast(reference, to: Int.self) }

        private static func entries(_ dictionary: CGPDFDictionaryRef) -> [String: CGPDFObjectRef] {
            var entries: [String: CGPDFObjectRef] = [:]
            CGPDFDictionaryApplyBlock(dictionary, { key, object, _ in entries[String(cString: key)] = object; return true }, nil)
            return entries
        }

        private static func name(_ dictionary: CGPDFDictionaryRef, _ key: String) -> String {
            var name: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(dictionary, key, &name), let name else { return "" }
            return String(cString: name)
        }

        private static func escaped(_ name: String) -> String {
            name.utf8.map { byte in
                (33...126).contains(byte) && !"()<>[]{}/%#".utf8.contains(byte) ? String(UnicodeScalar(byte)) : String(format: "#%02X", byte)
            }.joined()
        }

        /// PDF numbers have no exponent.
        private static func real(_ number: CGFloat) -> String {
            guard number.isFinite else { return "0" }
            var text = String(format: "%.10f", Double(number))
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
            return text
        }

        private static func deflate(_ data: Data) throws -> Data {
            var length = compressBound(uLong(data.count))
            var output = Data(count: Int(length))
            let status = output.withUnsafeMutableBytes { target in
                data.withUnsafeBytes { source in
                    compress2(target.bindMemory(to: Bytef.self).baseAddress, &length,
                              source.bindMemory(to: Bytef.self).baseAddress, uLong(data.count), Z_DEFAULT_COMPRESSION)
                }
            }
            guard status == Z_OK else { throw LayoutRenderError.cannotCreateOutput }
            output.count = Int(length)
            return output
        }

        /// Text made here is ASCII but for the marker in the header, whose bytes are the code points.
        private mutating func put(_ text: String) {
            buffer.append(contentsOf: text.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) })
        }

        private mutating func begin(_ number: Int) throws {
            offsets[number] = position + buffer.count
            put("\(number) 0 obj\n")
        }

        private mutating func flush() throws {
            try handle.write(contentsOf: buffer)
            position += buffer.count
            buffer.removeAll(keepingCapacity: true)
        }
    }
}
