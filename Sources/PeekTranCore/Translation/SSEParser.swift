import Foundation

/// Incremental parser for a `text/event-stream` body (server-sent events).
///
/// Bytes are split into lines **before** anything is decoded, so a multi-byte
/// character cut in two by a chunk boundary is never seen half-way. Only the
/// `data` field matters here; `event`, `id`, `retry` and `:` comments are
/// skipped. Line endings may be `\n`, `\r\n` or a lone `\r`.
public struct SSEParser: Sendable {
    private var pending: [UInt8] = []
    private var data: [String] = []
    private var sawCarriageReturn = false

    public init() {}

    /// Feeds the next chunk; returns the `data` of every event it completed.
    public mutating func feed(_ chunk: Data) -> [String] {
        var events: [String] = []
        for byte in chunk {
            if sawCarriageReturn {
                sawCarriageReturn = false
                if byte == 0x0A { continue } // the \n of a \r\n pair
            }
            switch byte {
            case 0x0A:
                finishLine(into: &events)
            case 0x0D:
                sawCarriageReturn = true
                finishLine(into: &events)
            default:
                pending.append(byte)
            }
        }
        return events
    }

    /// The stream ended: an event that was not followed by a blank line is still delivered.
    public mutating func finish() -> [String] {
        var events: [String] = []
        if !pending.isEmpty { finishLine(into: &events) }
        if !data.isEmpty {
            events.append(data.joined(separator: "\n"))
            data = []
        }
        return events
    }

    private mutating func finishLine(into events: inout [String]) {
        let line = String(decoding: pending, as: UTF8.self)
        pending.removeAll(keepingCapacity: true)
        if line.isEmpty {
            if !data.isEmpty {
                events.append(data.joined(separator: "\n"))
                data = []
            }
            return
        }
        if line.hasPrefix(":") { return }
        let field: Substring
        var value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            value = line[line.index(after: colon)...]
            if value.hasPrefix(" ") { value = value.dropFirst() }
        } else {
            field = Substring(line)
            value = ""
        }
        if field == "data" { data.append(String(value)) }
    }
}

/// Decodes UTF-8 that arrives in arbitrary byte pieces — a token of a
/// byte-level tokenizer may carry only part of a character — yielding text
/// only for complete characters. Bytes that can never be valid become U+FFFD
/// (as `String(decoding:as:)` does); a sequence still open at `finish()` too.
public struct UTF8StreamDecoder: Sendable {
    private var held: [UInt8] = []

    public init() {}

    /// Appends `bytes`; returns the text they completed (possibly empty).
    public mutating func append(_ bytes: [UInt8]) -> String {
        held.append(contentsOf: bytes)
        let keep = Self.incompleteTailLength(of: held)
        guard keep < held.count else { return "" }
        let complete = Array(held[..<(held.count - keep)])
        held = Array(held[(held.count - keep)...])
        return String(decoding: complete, as: UTF8.self)
    }

    /// Whatever is still held, decoded as best as possible.
    public mutating func finish() -> String {
        defer { held = [] }
        return String(decoding: held, as: UTF8.self)
    }

    /// How many trailing bytes form the start of a character whose remaining
    /// bytes have not arrived yet (0 when the buffer ends on a boundary).
    static func incompleteTailLength(of bytes: [UInt8]) -> Int {
        var index = bytes.count - 1
        var continuation = 0
        while index >= 0, continuation < 3, bytes[index] & 0xC0 == 0x80 {
            index -= 1
            continuation += 1
        }
        guard index >= 0 else { return 0 }
        let lead = bytes[index]
        let expected: Int
        switch lead {
        case 0xC2...0xDF: expected = 2
        case 0xE0...0xEF: expected = 3
        case 0xF0...0xF4: expected = 4
        default: return 0 // ASCII, or a byte that can never start a valid sequence
        }
        let have = continuation + 1
        return have < expected ? have : 0
    }
}
