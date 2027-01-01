import Foundation

/// What the page analysis found: the blocks, in reading order, and what it had to leave out.
public struct LayoutAnalysis: Equatable, Sendable {
    public var blocks: [LayoutBlock]
    /// Lines no block claimed: they stay English.
    public var unassignedLineIDs: [String]
    public var notes: [LayoutAnalysisNote]
    /// What the service said the call cost, when it said.
    public var usage: TokenUsage?

    public init(blocks: [LayoutBlock], unassignedLineIDs: [String] = [], notes: [LayoutAnalysisNote] = [], usage: TokenUsage? = nil) {
        self.blocks = blocks; self.unassignedLineIDs = unassignedLineIDs; self.notes = notes; self.usage = usage
    }
}

/// Something the validation changed in the model's answer. Counts only: never the page's text.
public enum LayoutAnalysisNote: Equatable, Sendable {
    case unknownLineIDs(Int)
    case repeatedLines(Int)
    case emptyBlocksDropped(Int)
    case malformedBlocksDropped(Int)
    case unknownRoles(Int)
    case danglingContinuation
}

public enum LayoutAnalysisError: Error, Equatable, Sendable {
    /// No JSON object in the answer.
    case noJSON
    /// JSON, but not the expected shape (no `blocks` array).
    case wrongShape
    /// Nothing usable was left after validation.
    case noBlocks
}

/// Looks at a page (image and text lines) and groups the lines into blocks. The panel and the page job only
/// know this protocol, never a concrete service.
public protocol PageLayoutAnalyzer: Sendable {
    func analyze(lines: [LayoutLine], image: PageImage) async throws -> LayoutAnalysis
}
