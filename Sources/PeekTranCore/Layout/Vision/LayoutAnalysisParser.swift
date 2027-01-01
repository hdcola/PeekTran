import Foundation

/// Reads the model's answer into blocks and checks it against the lines of the page. The model only groups line
/// ids and labels them: a line id that does not exist is dropped, a line in two blocks stays in the first, a block
/// that ends up empty is dropped. Nothing the answer says is followed as an instruction.
public enum LayoutAnalysisParser {
    public static func parse(_ answer: String, lines: [LayoutLine]) throws -> LayoutAnalysis {
        guard let json = firstJSONObject(in: answer) else { throw LayoutAnalysisError.noJSON }
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let rawBlocks = object["blocks"] as? [Any] else { throw LayoutAnalysisError.wrongShape }

        let known = Set(lines.map(\.id))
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
            blocks.append(LayoutBlock(
                id: "b\(blocks.count + 1)", role: role, lineIDs: kept,
                bold: entry["bold"] as? Bool ?? false, serif: entry["serif"] as? Bool ?? false,
                translate: entry["translate"] as? Bool ?? true, continuesNext: entry["continues_next"] as? Bool ?? false))
        }
        guard !blocks.isEmpty else { throw LayoutAnalysisError.noBlocks }

        var notes: [LayoutAnalysisNote] = []
        if unknown > 0 { notes.append(.unknownLineIDs(unknown)) }
        if repeated > 0 { notes.append(.repeatedLines(repeated)) }
        if empty > 0 { notes.append(.emptyBlocksDropped(empty)) }
        if malformed > 0 { notes.append(.malformedBlocksDropped(malformed)) }
        if badRoles > 0 { notes.append(.unknownRoles(badRoles)) }
        // A paragraph cannot go on after the last block.
        if blocks[blocks.count - 1].continuesNext {
            blocks[blocks.count - 1].continuesNext = false
            notes.append(.danglingContinuation)
        }
        return LayoutAnalysis(blocks: blocks, unassignedLineIDs: lines.map(\.id).filter { !claimed.contains($0) }, notes: notes)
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
