import Foundation

/// Turns the raw text a local model has produced so far into what the panel
/// may show while generation is still running.
///
/// The final answer goes through `HYMT3Translator.cleanOutput` and
/// `EntityMasker.restore`; running the same on a half-finished answer would
/// flash things that are about to disappear: a `⟦0` whose bracket has not
/// arrived (it would show the entity's number or nothing), a `Translat` that
/// turns out to be a `Translation:` label, a code fence's info string. Those
/// tails are held back until they resolve, so the text a user sees only ever
/// grows, and never contains a masking placeholder.
enum LocalStreamingOutput {
    static func display(raw: String, verbatim: [String]) -> String {
        var text = raw
        // A placeholder that is still being written.
        if let open = text.lastIndex(of: "⟦"), !text[open...].contains("⟧") {
            text = String(text[..<open])
        }
        // A placeholder whose opening bracket the model dropped ("0⟧"): the
        // number is held until the next piece shows whether a ⟧ follows.
        if !verbatim.isEmpty {
            while let last = text.last, last.isASCII, last.isNumber { text.removeLast() }
        }
        if isUnresolvedHead(text) { return "" }
        return EntityMasker.restore(translation: HYMT3Translator.cleanOutput(text), verbatim: verbatim)
    }

    /// The start of an answer that may still turn out to be a markdown fence or
    /// a "Translation:" label, both of which `cleanOutput` removes.
    static func isUnresolvedHead(_ text: String) -> Bool {
        let head = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !head.isEmpty else { return false }
        if head.allSatisfy({ $0 == "`" }) { return true }
        if head.hasPrefix("```"), !head.contains("\n") { return true }
        return HYMT3Translator.translationLabels.contains { $0.count > head.count && $0.hasPrefix(head) }
    }
}
