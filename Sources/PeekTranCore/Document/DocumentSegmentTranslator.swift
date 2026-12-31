import Foundation

/// Translates one segment's text through a `TextTranslator` and checks the
/// result.
///
/// Markdown link, image and reference syntax is never given to a backend:
/// `InlineMarkdown.split` cuts a paragraph at the brackets and targets, only
/// the text between them (link text, image alt text, the words around a link)
/// is translated, and the syntax is put back untouched. Apple Translation
/// turns `(`, `!` and `]` into full-width forms and drops reference labels, so
/// repairing them afterwards cannot be relied on.
///
/// With `strict`, code spans and bare URLs are cut out too. That costs the
/// sentence around them its context, so it is the second attempt, after a
/// backend changed one of them.
///
/// A long piece of text is split by `SelectionTextChunker` and its translated
/// chunks joined the way the selection panel joins them.
public enum DocumentSegmentTranslator {
    public static func translate(
        _ body: String, translator: TextTranslator, sourceCode: String?, targetCode: String, strict: Bool = false
    ) async throws -> String {
        let joinsWithoutSpaces = SelectionLanguageDirection.joinsWithoutSpaces(targetCode)
        var result = ""
        for part in InlineMarkdown.split(body, strict: strict) {
            try Task.checkCancellation()
            switch part {
            case .syntax(let text):
                result += text
            case .text(let text):
                let core = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard DocumentSegment.hasTranslatableText(core) else {
                    result += text
                    continue
                }
                let leading = String(text.prefix { $0.isWhitespace })
                let trailing = String(text.reversed().prefix { $0.isWhitespace }.reversed())
                let translated = try await translateText(
                    core, translator: translator, sourceCode: sourceCode, targetCode: targetCode)
                // Chinese and Japanese have no spaces to keep around a link.
                result += (joinsWithoutSpaces ? "" : leading) + translated + (joinsWithoutSpaces ? "" : trailing)
            }
        }
        // A backend that answers over several lines for one paragraph: keep it one line.
        let oneLine = result.split(separator: "\n", omittingEmptySubsequences: true).joined(separator: " ")
        guard !oneLine.trimmingCharacters(in: .whitespaces).isEmpty else { throw TranslationError.emptyResponse }
        return oneLine
    }

    private static func translateText(
        _ text: String, translator: TextTranslator, sourceCode: String?, targetCode: String
    ) async throws -> String {
        var result = ""
        var pendingSoftBreak = false
        for piece in SelectionTextChunker.pieces(of: text) {
            try Task.checkCancellation()
            switch piece {
            case .verbatim(let verbatim):
                result += verbatim
            case .softBreak:
                pendingSoftBreak = true
            case .text(let chunk):
                let request = TranslationRequest(text: chunk, sourceCode: sourceCode, targetCode: targetCode)
                let translated = try await translator.translate(request)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                // A chat model that thinks aloud before a short label's translation, or answers
                // it instead of translating it.
                var accepted = translated
                if looksRunaway(source: chunk, translation: accepted) {
                    guard let tail = translationAfterPreamble(source: chunk, answer: accepted) else {
                        throw DocumentError.unexpectedAnswer
                    }
                    accepted = tail
                }
                if pendingSoftBreak, !SelectionLanguageDirection.joinsWithoutSpaces(targetCode) { result += " " }
                pendingSoftBreak = false
                result += accepted
            }
        }
        return result
    }

    // MARK: - Protected text

    /// Backtick code spans and URLs in `text`. A translation that drops or
    /// rewrites one of them is not trusted. (Link and image syntax needs no
    /// check: it never passes through the backend.)
    static func protectedTokens(in text: String) -> [String] {
        var tokens: [String] = []
        for match in text.matches(of: #/`[^`\n]+`/#) { tokens.append(String(match.output)) }
        for match in text.matches(of: #/https?:\/\/[^\s<>"'`]+/#) {
            var url = String(match.output)
            while let last = url.last, ".,;:!?)]}".contains(last) { url.removeLast() }
            if url.count > 8 { tokens.append(url) }
        }
        return tokens
    }

    public static func preservesProtectedText(source: String, translation: String) -> Bool {
        protectedTokens(in: source).allSatisfy { translation.contains($0) }
    }

    // MARK: - Answers that are not translations

    /// A thinking model often answers a short label as "<reasoning that ends
    /// with a colon>\n\n<translation>" (`The user sent "No" … Translating to
    /// Simplified Chinese:\n\n不`). The translation is taken from the end of
    /// such an answer only when all of these hold: the text before the last
    /// blank line ends with a colon (it introduces the translation), the rest is
    /// one short line, and that line passes the checks an answer has to pass
    /// (no assistant talk, no explanation). Anything else is rejected as before.
    static func translationAfterPreamble(source: String, answer: String) -> String? {
        guard let split = answer.range(of: "\n\n", options: .backwards) else { return nil }
        let preamble = answer[..<split.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        guard preamble.hasSuffix(":") || preamble.hasSuffix("：") else { return nil }
        var tail = answer[split.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        // Quotes some models put around it.
        for (open, close) in [("\"", "\""), ("“", "”"), ("「", "」")] where tail.hasPrefix(open) && tail.hasSuffix(close) && tail.count >= 2 {
            tail = String(tail.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        guard !tail.isEmpty, !tail.contains("\n"), !looksRunaway(source: source, translation: tail) else { return nil }
        // A target-language answer is not the English preamble repeated.
        return tail == preamble ? nil : tail
    }

    /// A chat model asked to translate a few words sometimes answers instead:
    /// a reply, an explanation, a self-introduction, an invented paragraph.
    /// Recognised by length (the longest honest expansion, Chinese into
    /// English, is about three times), by line breaks the source did not have,
    /// by emphasis marks the source did not have, and by assistant phrases.
    /// Deliberately not: "the answer contains the source word". A model that
    /// repeats a short word beside its translation ("No" → "No，不") is wrong
    /// but harmless, and rejecting it fails honest answers; a missed
    /// explanation costs less than a refused translation.
    public static func looksRunaway(source: String, translation: String) -> Bool {
        let limit = source.count <= 40 ? source.count * 4 + 12 : source.count * 4 + 40
        if translation.count > limit { return true }
        if translation.contains("\n"), !source.contains("\n") { return true }
        if translation.contains("**"), !source.contains("**") { return true }
        let lowered = translation.lowercased()
        let loweredSource = source.lowercased()
        for phrase in assistantPhrases where lowered.contains(phrase) && !loweredSource.contains(phrase) { return true }
        return false
    }

    private static let assistantPhrases = [
        "as an ai", "ai assistant", "language model", "i'm qwen", "i am qwen", "how can i help", "happy to help",
        "作为一个ai", "作为ai", "人工智能助手", "我是通义", "我是qwen", "有什么可以帮", "请问还有", "可以帮助您", "anything else",
        // Explaining the text instead of translating it.
        "本身已是", "若需翻译", "意思是", "translates to", "translation of",
    ]
}

/// Cuts a paragraph into the Markdown syntax that must not be translated
/// (brackets, link/image targets, reference labels, footnote references) and
/// the text around it.
enum InlineMarkdown {
    enum Part: Equatable {
        case text(String)
        case syntax(String)
    }

    /// `[^note]`, `![` / `[`, `](dest "title")`, `][label]` / `][]`, and a lone `]`.
    private static let syntax = #/
        \[\^[^\]\s]+\]
        | !?\[
        | \]\([^()\s]*(?:\([^()\s]*\)[^()\s]*)*(?:\s+"[^"]*")?\)
        | \]\[[^\]\[]*\]
        | \]
        /#.ignoresCase(false)

    static func split(_ text: String, strict: Bool = false) -> [Part] {
        var parts: [Part] = []
        var cursor = text.startIndex
        // Code spans are kept whole, so brackets inside them are not syntax.
        let spans = text.matches(of: #/`[^`\n]+`/#).map(\.range)
        // Strict: the code spans and bare URLs are syntax as well (a URL inside a link target is already).
        var extra: [(range: Range<String.Index>, text: String)] = []
        if strict {
            extra += spans.map { ($0, String(text[$0])) }
            for match in text.matches(of: #/https?:\/\/[^\s<>"'`\]\[]+/#) {
                var end = match.range.upperBound
                while end > match.range.lowerBound, ".,;:!?)}".contains(text[text.index(before: end)]) { end = text.index(before: end) }
                if !spans.contains(where: { $0.overlaps(match.range) }), !text[..<match.range.lowerBound].hasSuffix("](") {
                    extra.append((match.range.lowerBound..<end, String(text[match.range.lowerBound..<end])))
                }
            }
        }
        func append(_ part: Part) {
            if case .text(let new) = part, case .text(let old)? = parts.last {
                parts[parts.count - 1] = .text(old + new)
            } else if case .syntax(let new) = part, case .syntax(let old)? = parts.last {
                parts[parts.count - 1] = .syntax(old + new)
            } else {
                parts.append(part)
            }
        }
        var found: [(range: Range<String.Index>, text: String)] = extra
        for match in text.matches(of: syntax) where !spans.contains(where: { $0.overlaps(match.range) }) {
            // A bare URL inside a link target is part of the target.
            if extra.contains(where: { $0.range.overlaps(match.range) }) { continue }
            found.append((match.range, String(match.output)))
        }
        for item in found.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) where item.range.lowerBound >= cursor {
            if item.range.lowerBound > cursor { append(.text(String(text[cursor..<item.range.lowerBound]))) }
            append(.syntax(item.text))
            cursor = item.range.upperBound
        }
        if cursor < text.endIndex { append(.text(String(text[cursor...]))) }
        return parts
    }
}
