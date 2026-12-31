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
/// `Mode` says how much is cut out before the backend sees the text: `.whole`
/// gives it the paragraph as it is (best context; a backend that is good with
/// Markdown keeps the syntax), `.split` cuts out link/image/reference syntax,
/// `.strict` also code spans and bare URLs. The runner starts with `.whole`
/// and moves on when the answer changed a link, URL or code span, or is not a
/// translation.
///
/// A long piece of text is split by `SelectionTextChunker` and its translated
/// chunks joined the way the selection panel joins them.
public enum DocumentSegmentTranslator {
    public enum Mode: Sendable { case whole, split, strict }

    public static func translate(
        _ body: String, translator: TextTranslator, sourceCode: String?, targetCode: String, mode: Mode = .split
    ) async throws -> String {
        let joinsWithoutSpaces = SelectionLanguageDirection.joinsWithoutSpaces(targetCode)
        var result = ""
        for part in InlineMarkdown.parts(of: body, mode: mode) {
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
                let accepted = isShortLabel(chunk, targetCode: targetCode)
                    ? try await translateShortLabel(chunk, translator: translator, sourceCode: sourceCode, targetCode: targetCode)
                    : try await translateChunk(chunk, as: chunk, translator: translator, sourceCode: sourceCode, targetCode: targetCode)
                if pendingSoftBreak, !SelectionLanguageDirection.joinsWithoutSpaces(targetCode) { result += " " }
                pendingSoftBreak = false
                result += accepted
            }
        }
        return result
    }


    /// One backend call and the checks an answer has to pass; throws `unexpectedAnswer`
    /// when it is not a translation.
    private static func translateChunk(
        _ chunk: String, as asked: String, translator: TextTranslator, sourceCode: String?, targetCode: String
    ) async throws -> String {
        let request = TranslationRequest(text: asked, sourceCode: sourceCode, targetCode: targetCode)
        let translated = try await translator.translate(request).trimmingCharacters(in: .whitespacesAndNewlines)
        // A chat model that thinks aloud before a short label's translation, or answers
        // it instead of translating it.
        var accepted = translated
        if looksRunaway(source: chunk, translation: accepted) {
            guard let tail = translationAfterPreamble(source: chunk, answer: accepted) else {
                throw DocumentError.unexpectedAnswer
            }
            accepted = tail
        }
        if hasStrayLatin(source: chunk, translation: accepted, targetCode: targetCode) { throw DocumentError.unexpectedAnswer }
        // A plain lowercase word given back as it is ("done" → "done") was not translated.
        if isUntranslatedEcho(source: chunk, translation: accepted, targetCode: targetCode) { throw DocumentError.unexpectedAnswer }
        return accepted
    }

    /// "Confidential", "Supplier": one capitalised word of six letters or more, which a model can leave
    /// as it is either because it is a name or because it did not translate it.
    static func isCapitalisedWord(_ text: String) -> Bool {
        guard text.count >= 6, let first = text.first, first.isUppercase, first.isASCII else { return false }
        return text.dropFirst().allSatisfy { $0.isLowercase && $0.isASCII }
    }

    /// One to three words with no sentence punctuation, for a Chinese, Japanese or Korean target:
    /// a table cell, status or label. Chat models answer these with an explanation, the word
    /// unchanged or something unrelated far more often than a sentence, and the wording that
    /// gets them to translate is different.
    static func isShortLabel(_ text: String, targetCode: String) -> Bool {
        guard isCJKTarget(targetCode), !text.contains("\n"), text.count <= 30 else { return false }
        return text.split(separator: " ").count <= 3 && !text.contains { ".!?;:。！？".contains($0) }
    }

    /// A short label is asked as it is; when the answer is not a translation, again with a
    /// capital first letter (case means nothing in the target language, and a capitalised
    /// word reads as a word to translate), then as a table cell (`| Done |`, the pipes are
    /// taken off the answer). All of them failing is a rejected answer, which the runner
    /// counts as a failed paragraph.
    private static func translateShortLabel(
        _ chunk: String, translator: TextTranslator, sourceCode: String?, targetCode: String
    ) async throws -> String {
        let capitalised = chunk.prefix(1).uppercased() + chunk.dropFirst()
        // A word like "Confidential" may come back unchanged because it is a name; that is
        // only believed when every form of the question gave it.
        var echoed: String?
        for form in capitalised == chunk ? [chunk, "| \(chunk) |"] : [chunk, capitalised, "| \(capitalised) |"] {
            try Task.checkCancellation()
            do {
                var answer = try await translateChunk(chunk, as: form, translator: translator, sourceCode: sourceCode, targetCode: targetCode)
                if form.hasPrefix("|") {
                    answer = answer.trimmingCharacters(in: CharacterSet(charactersIn: "| ").union(.whitespacesAndNewlines))
                    guard !answer.isEmpty, !answer.contains("|") else { continue }
                }
                if isCapitalisedWord(chunk), answer.lowercased() == chunk.lowercased() {
                    echoed = answer
                    continue
                }
                return answer
            } catch DocumentError.unexpectedAnswer {
                continue
            } catch TranslationError.truncated {
                // A model that runs on for a one-word label is not translating it either.
                continue
            }
        }
        if let echoed { return echoed }
        throw DocumentError.unexpectedAnswer
    }

    // MARK: - Protected text

    /// Backtick code spans, URLs, and the syntax of Markdown links, images and
    /// reference links in `text`. A translation that drops or rewrites one of
    /// them is not trusted.
    static func protectedTokens(in text: String) -> [String] {
        var tokens: [String] = []
        for match in text.matches(of: #/`[^`\n]+`/#) { tokens.append(String(match.output)) }
        for match in text.matches(of: InlineMarkdown.linkTarget) { tokens.append(String(match.output)) }
        for match in text.matches(of: InlineMarkdown.referenceLabel) { tokens.append(String(match.output)) }
        for match in text.matches(of: #/https?:\/\/[^\s<>"'`]+/#) {
            var url = String(match.output)
            while let last = url.last, ".,;:!?)]}".contains(last) { url.removeLast() }
            if url.count > 8 { tokens.append(url) }
        }
        return tokens
    }

    public static func preservesProtectedText(source: String, translation: String) -> Bool {
        guard protectedTokens(in: source).allSatisfy({ translation.contains($0) }) else { return false }
        // Image marks and brackets that a backend turned into full-width ones or dropped.
        if source.contains("!["), translation.components(separatedBy: "![").count < source.components(separatedBy: "![").count { return false }
        for bracket in ["[", "]"] where source.components(separatedBy: bracket).count > translation.components(separatedBy: bracket).count {
            return false
        }
        return true
    }

    /// Lowercase words that stay as they are in Chinese, Japanese and Korean text.
    private static let keptWords: Set<String> = [
        "json", "yaml", "toml", "html", "http", "https", "curl", "sudo", "bash", "rust", "swift", "node", "java",
        "perl", "ruby", "docker", "nginx", "redis", "linux", "macos", "unix", "ssh", "python", "github", "gitlab",
    ]

    /// An answer that is the text itself (or has it in it), for a text that is plain lowercase words (no capital,
    /// digit or symbol, so not a name, code or abbreviation) and a Chinese, Japanese or Korean
    /// target: the backend did not translate it. Other targets share too many words with English
    /// to tell.
    static func isUntranslatedEcho(source: String, translation: String, targetCode: String) -> Bool {
        guard isCJKTarget(targetCode) else { return false }
        let letters = source.filter { $0.isLetter }
        guard letters.count >= 4, source.allSatisfy({ ($0.isASCII && $0.isLowercase) || $0 == " " || $0 == "-" }),
              !keptWords.contains(source) else { return false }
        func bare(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0 == " " }.trimmingCharacters(in: .whitespaces) }
        // Also the text followed or preceded by its translation ("planned → 计划的").
        let barest = bare(source)
        if bare(translation) == barest { return true }
        return bare(translation).contains(barest) && translation.contains { "→=:：—".contains($0) }
    }

    private static func isCJKTarget(_ code: String) -> Bool {
        ["zh", "ja", "ko", "yue"].contains(code.lowercased().split(separator: "-").first.map(String.init) ?? "")
    }

    /// An answer in Chinese, Japanese or Korean with an English word in it that the
    /// text did not have ("Response基本支持" for "basic support") is a model
    /// adding to the text, not translating it.
    static func hasStrayLatin(source: String, translation: String, targetCode: String) -> Bool {
        guard isCJKTarget(targetCode) else { return false }
        let loweredSource = source.lowercased()
        return translation.matches(of: #/[A-Za-z]{5,}/#).contains { !loweredSource.contains($0.output.lowercased()) }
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

    /// `](dest)` / `](dest "title")` and `][label]`, for checking that they survived.
    static let linkTarget = #/\]\([^()\s]+(?:\([^()\s]*\)[^()\s]*)*\)/#
    static let referenceLabel = #/\]\[[^\]\[\^\s][^\]\[]*\]/#

    static func parts(of text: String, mode: DocumentSegmentTranslator.Mode) -> [Part] {
        switch mode {
        case .whole: return [.text(text)]
        case .split: return split(text)
        case .strict: return split(text, strict: true)
        }
    }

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
