import Foundation

/// Reads the model's answer into blocks and checks it against the lines of the page. The model only groups line
/// ids and labels them: a line id that does not exist is dropped, a line in two blocks stays in the first, a block
/// that ends up empty is dropped. Nothing the answer says is followed as an instruction.
public enum LayoutAnalysisParser {
    public static func parse(_ answer: String, lines: [LayoutLine]) throws -> LayoutAnalysis {
        let object = firstJSONObject(in: answer).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        // Some answers are the list of blocks itself, without the object around it.
        guard let rawBlocks = object?["blocks"] as? [Any] ?? bareBlocks(in: answer) else {
            throw object == nil ? LayoutAnalysisError.noJSON : LayoutAnalysisError.wrongShape
        }

        let known = Set(lines.map(\.id))
        let byID = Dictionary(lines.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var claimed = Set<String>()
        var blocks: [LayoutBlock] = []
        var unknown = 0, repeated = 0, empty = 0, malformed = 0, badRoles = 0
        for raw in rawBlocks {
            guard let entry = raw as? [String: Any], let ids = entry["lines"] as? [Any] else { malformed += 1; continue }
            var kept: [String] = []
            for id in ids {
                guard let id = id as? String else { malformed += 1; continue }
                if !known.contains(id) { unknown += 1; continue }
                if claimed.contains(id) { repeated += 1; continue }
                claimed.insert(id)
                kept.append(id)
            }
            if kept.isEmpty { empty += 1; continue }
            var role = LayoutRole.other
            if let name = entry["role"] as? String, let parsed = LayoutRole(rawValue: name) { role = parsed } else { badRoles += 1 }
            var translate = entry["translate"] as? Bool ?? true
            // Fixed by role or by what the text is, not by the model's choice (it chose differently from page to page).
            if role.isNeverTranslated { translate = false }
            else if translate, Self.looksLikeCode(kept.compactMap { byID[$0]?.text }.joined(separator: " ")) { translate = false }
            blocks.append(LayoutBlock(
                id: "b\(blocks.count + 1)", role: role, lineIDs: kept,
                bold: entry["bold"] as? Bool ?? false, serif: entry["serif"] as? Bool ?? false,
                translate: translate, continuesNext: entry["continues_next"] as? Bool ?? false))
        }
        guard !blocks.isEmpty else { throw LayoutAnalysisError.noBlocks }

        var notes: [LayoutAnalysisNote] = []
        if unknown > 0 { notes.append(.unknownLineIDs(unknown)) }
        if repeated > 0 { notes.append(.repeatedLines(repeated)) }
        if empty > 0 { notes.append(.emptyBlocksDropped(empty)) }
        if malformed > 0 { notes.append(.malformedBlocksDropped(malformed)) }
        if badRoles > 0 { notes.append(.unknownRoles(badRoles)) }
        // A paragraph cannot go on after the last running-text block of the page (the model marks the page's last paragraph
        // when the sentence goes on overleaf), and only running text continues at all.
        var dangling = false
        for index in blocks.indices where blocks[index].continuesNext {
            let hasNext = blocks[(index + 1)...].contains { $0.role.isRunningText }
            if !blocks[index].role.isRunningText || !hasNext {
                blocks[index].continuesNext = false
                dangling = true
            }
        }
        if dangling { notes.append(.danglingContinuation) }
        return LayoutAnalysis(blocks: blocks, unassignedLineIDs: lines.map(\.id).filter { !claimed.contains($0) }, notes: notes)
    }

    /// A printer's or issue code (`C002`, `NO-TR 3`): short, with no lower-case letters. Not text to translate.
    static func looksLikeCode(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 10, trimmed.contains(where: \.isNumber) else { return false }
        return !trimmed.contains(where: \.isLowercase) && trimmed.allSatisfy { $0.isUppercase || $0.isNumber || " -./".contains($0) }
    }

    private static func bareBlocks(in text: String) -> [Any]? {
        guard let close = text.lastIndex(of: "]") else { return nil }
        var from = text.startIndex
        while let open = text[from..<close].firstIndex(of: "[") {
            if let list = try? JSONSerialization.jsonObject(with: Data(text[open...close].utf8)) as? [[String: Any]],
               list.contains(where: { $0["lines"] != nil }) { return list }
            from = text.index(after: open)
        }
        return nil
    }

    /// The first complete `{…}` in the text, skipping braces inside strings. Handles an answer wrapped in
    /// Markdown fences (also nested or repeated) or with explanations before and after. Candidates that are not valid
    /// JSON (a `{placeholder}` in the explanation) are skipped.
    static func firstJSONObject(in text: String) -> String? {
        let chars = Array(text)
        var start = 0
        while start < chars.count {
            guard let open = chars[start...].firstIndex(of: "{") else { return nil }
            if let end = matchingBrace(chars, from: open) {
                let candidate = String(chars[open...end])
                if (try? JSONSerialization.jsonObject(with: Data(candidate.utf8))) is [String: Any] { return candidate }
            }
            start = open + 1
        }
        return nil
    }

    private static func matchingBrace(_ chars: [Character], from open: Int) -> Int? {
        var depth = 0, inString = false, escaped = false
        for index in open..<chars.count {
            let c = chars[index]
            if inString {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
                continue
            }
            switch c {
            case "\"": inString = true
            case "{": depth += 1
            case "}":
                depth -= 1
                if depth == 0 { return index }
            default: break
            }
        }
        return nil
    }
}
