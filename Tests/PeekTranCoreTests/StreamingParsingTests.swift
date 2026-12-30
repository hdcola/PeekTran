import Foundation
import Testing
@testable import PeekTranCore

@Suite("SSE parsing and UTF-8 buffering")
struct StreamingParsingTests {
    private func events(_ chunks: [String]) -> [String] {
        var parser = SSEParser()
        var all: [String] = []
        for chunk in chunks { all += parser.feed(Data(chunk.utf8)) }
        return all + parser.finish()
    }

    @Test("events end at a blank line; comments, other fields and [DONE] pass through as data")
    func basics() {
        let all = events([": keep-alive\n\nevent: message\ndata: {\"a\":1}\n\ndata: [DONE]\n\n"])
        #expect(all == ["{\"a\":1}", "[DONE]"])
    }

    @Test("CRLF, lone CR and a CRLF split across chunks")
    func lineEndings() {
        #expect(events(["data: a\r\n\r\ndata: b\r\r"]) == ["a", "b"])
        #expect(events(["data: a\r", "\n\r", "\ndata: b\n\n"]) == ["a", "b"])
    }

    @Test("a multi-line event joins its data lines; a missing space after the colon is fine")
    func multiLine() {
        #expect(events(["data:one\ndata: two\n\n"]) == ["one\ntwo"])
    }

    @Test("an event cut into arbitrary chunks, even mid-character, is whole when delivered")
    func chunking() {
        let wire = Array("data: {\"t\":\"你好，世界🙂\"}\n\n".utf8)
        for size in [1, 2, 3, 5] {
            var parser = SSEParser()
            var all: [String] = []
            var index = 0
            while index < wire.count {
                all += parser.feed(Data(wire[index..<min(index + size, wire.count)]))
                index += size
            }
            #expect(all == ["{\"t\":\"你好，世界🙂\"}"], "chunk size \(size)")
        }
    }

    @Test("an event without its blank line is delivered when the stream ends")
    func unterminated() {
        #expect(events(["data: last"]) == ["last"])
    }

    @Test("the UTF-8 decoder holds an incomplete character back and releases it whole")
    func decoder() {
        var decoder = UTF8StreamDecoder()
        let bytes = Array("好🙂a".utf8) // 3 + 4 + 1 bytes
        var out = ""
        for byte in bytes {
            let piece = decoder.append([byte])
            // Never a replacement character mid-way.
            #expect(!piece.contains("\u{FFFD}"))
            out += piece
        }
        #expect(out == "好🙂a")
        #expect(decoder.finish() == "")
    }

    @Test("two-byte, three-byte and four-byte splits at every position")
    func decoderSplits() {
        let text = "é世🙂ñ中"
        let bytes = Array(text.utf8)
        for cut in 0...bytes.count {
            var decoder = UTF8StreamDecoder()
            let result = decoder.append(Array(bytes[..<cut])) + decoder.append(Array(bytes[cut...])) + decoder.finish()
            #expect(result == text, "cut at \(cut)")
        }
    }

    @Test("an invalid byte is replaced, a sequence still open at the end is flushed as one replacement")
    func decoderInvalid() {
        var decoder = UTF8StreamDecoder()
        #expect(decoder.append([0x61, 0xFF, 0x62]) == "a\u{FFFD}b")
        #expect(decoder.append([0xE4, 0xB8]) == "")
        #expect(decoder.finish() == "\u{FFFD}")
    }
}

@Suite("Local model streaming text")
struct LocalStreamingOutputTests {
    private let verbatim = ["https://example.com", "--flag"]

    @Test("a placeholder is never shown half-written, and is restored once complete")
    func placeholderNeverFlashes() {
        var shown: [String] = []
        let raw = "访问 ⟦0⟧ 并使用 ⟦1⟧ 选项"
        var prefix = ""
        for character in raw {
            prefix.append(character)
            shown.append(LocalStreamingOutput.display(raw: prefix, verbatim: verbatim))
        }
        for text in shown {
            #expect(!text.contains("⟦") && !text.contains("⟧"))
        }
        #expect(shown.last == "访问 https://example.com 并使用 --flag 选项")
        // …and the text only ever grows.
        for (earlier, later) in zip(shown, shown.dropFirst()) { #expect(later.hasPrefix(earlier)) }
    }

    @Test("a number whose opening bracket was dropped is held until it resolves")
    func droppedBracket() {
        #expect(LocalStreamingOutput.display(raw: "see 0", verbatim: verbatim) == "see")
        #expect(LocalStreamingOutput.display(raw: "see 0⟧", verbatim: verbatim) == "see https://example.com")
        // With nothing masked, digits are ordinary text.
        #expect(LocalStreamingOutput.display(raw: "chapter 2", verbatim: []) == "chapter 2")
    }

    @Test("a leaked label or code fence is held back until it is recognised")
    func labelAndFence() {
        #expect(LocalStreamingOutput.display(raw: "Transl", verbatim: []) == "")
        #expect(LocalStreamingOutput.display(raw: "Translation: 你", verbatim: []) == "你")
        #expect(LocalStreamingOutput.display(raw: "``", verbatim: []) == "")
        #expect(LocalStreamingOutput.display(raw: "```zh", verbatim: []) == "")
        #expect(LocalStreamingOutput.display(raw: "```zh\n你好", verbatim: []) == "你好")
        // Ordinary text that merely starts like a label is shown as soon as it differs.
        #expect(LocalStreamingOutput.display(raw: "Transport", verbatim: []) == "Transport")
    }

    @Test("the last display equals the final cleaned and restored text")
    func finalAgrees() {
        let raw = "\"访问 ⟦0⟧\""
        let final = EntityMasker.restore(translation: HYMT3Translator.cleanOutput(raw), verbatim: verbatim)
        #expect(LocalStreamingOutput.display(raw: raw, verbatim: verbatim) == final)
    }
}
