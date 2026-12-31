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

    /// URLs and backtick code spans in `text`. A translation that drops or
    /// rewrites one of them is not trusted.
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
}
