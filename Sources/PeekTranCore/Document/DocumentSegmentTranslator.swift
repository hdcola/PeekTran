import Foundation

/// Translates one segment's text through a `TextTranslator` and checks the
/// result. A long paragraph is split by `SelectionTextChunker` and its
/// translated chunks joined the way the selection panel joins them.
public enum DocumentSegmentTranslator {
    public static func translate(
        _ body: String, translator: TextTranslator, sourceCode: String?, targetCode: String
    ) async throws -> String {
        var result = ""
        var pendingSoftBreak = false
        for piece in SelectionTextChunker.pieces(of: body) {
            try Task.checkCancellation()
            switch piece {
            case .verbatim(let text):
                result += text
            case .softBreak:
                pendingSoftBreak = true
            case .text(let chunk):
                let request = TranslationRequest(text: chunk, sourceCode: sourceCode, targetCode: targetCode)
                let translated = try await translator.translate(request)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if pendingSoftBreak, !SelectionLanguageDirection.joinsWithoutSpaces(targetCode) { result += " " }
                pendingSoftBreak = false
                result += translated
            }
        }
        // A backend that answers over several lines for one paragraph: keep it one line.
        let oneLine = result.split(separator: "\n", omittingEmptySubsequences: true).joined(separator: " ")
        guard !oneLine.trimmingCharacters(in: .whitespaces).isEmpty else { throw TranslationError.emptyResponse }
        return oneLine
    }

    // MARK: - Protected text

    /// Markdown link/image targets `](dest)`, reference links `][ref]`, URLs and
    /// backtick code spans in `text`. A translation that drops or rewrites one
    /// of them is not trusted.
    static func protectedTokens(in text: String) -> [String] {
        var tokens: [String] = []
        for match in text.matches(of: #/`[^`\n]+`/#) { tokens.append(String(match.output)) }
        for match in text.matches(of: inlineLinkTarget) { tokens.append(String(match.output)) }
        for match in text.matches(of: referenceLinkLabel) { tokens.append(String(match.output)) }
        for match in text.matches(of: #/https?:\/\/[^\s<>"'`]+/#) {
            var url = String(match.output)
            while let last = url.last, ".,;:!?)]}".contains(last) { url.removeLast() }
            if url.count > 8 { tokens.append(url) }
        }
        return tokens
    }

    /// `](https://x/y)` and `](./page.md)` — the destination has no spaces; balanced parentheses are allowed.
    private static let inlineLinkTarget = #/\]\([^()\s]+(?:\([^()\s]*\)[^()\s]*)*\)/#
    /// `][ref]` of `[text][ref]` (but not the footnote form `[^1]`).
    private static let referenceLinkLabel = #/\]\[[^\]\[\^\s][^\]\[]*\]/#

    public static func preservesProtectedText(source: String, translation: String) -> Bool {
        protectedTokens(in: source).allSatisfy { translation.contains($0) }
    }

    /// Puts back link syntax a backend re-punctuated: Apple Translation turns
    /// `[text](url)` into `[文字]（url）` (full-width parentheses), which is no
    /// longer a link. Only the punctuation around a target that was in the
    /// source is repaired; anything else that differs is left for
    /// `preservesProtectedText` to reject.
    public static func repairingLinks(source: String, translation: String) -> String {
        var repaired = translation
        let targets = source.matches(of: inlineLinkTarget).map { String($0.output) }
        let labels = source.matches(of: referenceLinkLabel).map { String($0.output) }
        guard !targets.isEmpty || !labels.isEmpty else { return translation }
        // Full-width brackets the source did not have came from the backend.
        if !source.contains("［") && !source.contains("］") {
            repaired = repaired.replacingOccurrences(of: "［", with: "[").replacingOccurrences(of: "］", with: "]")
        }
        let close = "[\\]］】]", open = "[(（]", end = "[)）]"
        for target in targets where !repaired.contains(target) {
            let destination = String(target.dropFirst(2).dropLast())
            let pattern = "\(close)\\s*\(open)\\s*" + NSRegularExpression.escapedPattern(for: destination) + "\\s*\(end)"
            repaired = replace(pattern, in: repaired, with: "](\(destination))")
        }
        for label in labels where !repaired.contains(label) {
            let name = String(label.dropFirst(2).dropLast())
            let pattern = "\(close)\\s*[\\[［]\\s*" + NSRegularExpression.escapedPattern(for: name) + "\\s*\(close)"
            repaired = replace(pattern, in: repaired, with: "][\(name)]")
        }
        return repaired
    }

    private static func replace(_ pattern: String, in text: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(
            in: text, range: range, withTemplate: NSRegularExpression.escapedTemplate(for: replacement))
    }

    // MARK: - Runaway answers

    /// A chat model asked to translate a few words sometimes answers instead
    /// (a reply, an invented paragraph). A translation far longer than its
    /// source is not one; the longest honest expansion (Chinese into English)
    /// is about three times.
    public static func looksRunaway(source: String, translation: String) -> Bool {
        translation.count > source.count * 4 + 40
    }
}
