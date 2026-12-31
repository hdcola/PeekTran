import Foundation
import Testing
@testable import PeekTranCore

// Document translation against a real OpenAI-compatible endpoint (for example a Qwen
// server), to see what it really answers for short cells and whether the checks and
// the extraction in `DocumentSegmentTranslator` do the right thing with it.
//
// Skipped unless the environment names an endpoint, so `swift test` stays offline.
// Nothing about the endpoint or key is written to the repository or to the output.
//
//   PEEKTRAN_LIVE_API_BASE_URL=https://host/v1 \
//   PEEKTRAN_LIVE_API_MODEL=qwen... \
//   PEEKTRAN_LIVE_API_KEY=...            (optional for a server without a key)
//   PEEKTRAN_LIVE_API_TARGET=zh-CN       (optional, default zh-CN; the source is English)
//   swift test --filter LiveAPIDocumentTests
//
// The real request construction (`OpenAICompatibleTranslator`, prompt, thinking
// controls) and the real document code (`DocumentSegmentTranslator`,
// `DocumentTranslationRunner`) are used; this file only records the raw answers.

private enum LiveAPI {
    static let env = ProcessInfo.processInfo.environment
    static var baseURL: URL? { env["PEEKTRAN_LIVE_API_BASE_URL"].flatMap { URL(string: $0) } }
    static var model: String? { env["PEEKTRAN_LIVE_API_MODEL"] }
    static var key: String? { env["PEEKTRAN_LIVE_API_KEY"] }
    static var target: String { env["PEEKTRAN_LIVE_API_TARGET"] ?? "zh-CN" }
    static var configured: Bool { baseURL != nil && !(model ?? "").isEmpty }

    /// Anything printed goes through this: the endpoint's host, base URL and key never appear.
    static func redact(_ text: String) -> String {
        var result = text
        for secret in [env["PEEKTRAN_LIVE_API_BASE_URL"], baseURL?.host, key] {
            if let secret, !secret.isEmpty { result = result.replacingOccurrences(of: secret, with: "<redacted>") }
        }
        return result
    }

    static func show(_ text: String, limit: Int = 500) -> String {
        let clipped = text.count > limit ? String(text.prefix(limit)) + "…(\(text.count) chars)" : text
        return redact(clipped).replacingOccurrences(of: "\n", with: "⏎")
    }
}

/// Wraps the real translator and remembers each request and its raw answer or error.
private final class Recording: TextTranslator, @unchecked Sendable {
    struct Exchange { let request: String; let outcome: String }
    private let inner: TextTranslator
    private let lock = NSLock()
    private var stored: [Exchange] = []
    var exchanges: [Exchange] { lock.withLock { stored } }

    init(_ inner: TextTranslator) { self.inner = inner }

    func translate(_ request: TranslationRequest) async throws -> String {
        do {
            let answer = try await inner.translate(request)
            lock.withLock { stored.append(Exchange(request: request.text, outcome: "answer: " + LiveAPI.show(answer))) }
            return answer
        } catch {
            let name = (error as? TranslationError).map { "\($0)" } ?? "\(type(of: error))"
            lock.withLock { stored.append(Exchange(request: request.text, outcome: "error: " + LiveAPI.redact(name))) }
            throw error
        }
    }
}

private enum Documents {
    static let lowercaseCellsDocument = """
    | item | status | note |
    |---|---|---|
    | one | done | basic support |
    | two | planned | next milestone |
    | three | pending | needs review |
    | four | failed | retry later |
    | five | done | reading view only |
    """

    static let lettersDocument = """
    | A | B |
    |---|---|
    | A | Yes |
    | x | No |

    A

    - B
    """

    static let ynDocument = "| Yes | No |\n|---|---|\n"

    static let shortCellsDocument = """
    ---
    title: Short Cell Test
    ---

    # Short Cells

    Some quick answers that must be translated, not explained.

    | Answer | Verdict | Note |
    |--------|---------|--------|
    | Yes | Done | OK |
    | No | Pending | — |
    | 42 | Failed | N/A |

    A paragraph with a single word answer inline: the result was Yes, confirmed.

    Closing paragraph, plain text to translate.
    """

    static let sampleTableDocument = """
    | Format | Status | Notes |
    |--------|--------|-------|
    | Plain text | done | basic support |
    | Markdown | done | structure kept |
    | DOCX | Planned | next milestone |
    | PDF | Planned | reading view only |

    - See the [project page](https://example.com/docs) for details.
    """
}

@MainActor
@Suite(.serialized) struct LiveAPIDocumentTests {
    private func translator() -> Recording {
        // A test never goes through the app's settings; this is the same type the app builds.
        Recording(OpenAICompatibleTranslator(
            baseURL: LiveAPI.baseURL!, model: LiveAPI.model!, apiKey: LiveAPI.key, timeout: 90))
    }

    private func report(_ title: String, _ recording: Recording, _ lines: [String]) {
        print("\n=== LIVE: \(title) ===")
        for exchange in recording.exchanges { print("  asked: \(LiveAPI.show(exchange.request, limit: 120))\n    \(exchange.outcome)") }
        for line in lines { print("  \(line)") }
    }

    @Test(.enabled(if: LiveAPI.configured), arguments: ["No", "Done", "Yes", "Planned", "OK", "N/A", "done", "planned", "pending", "failed"])
    func shortCell(_ cell: String) async throws {
        let recording = translator()
        var verdict: String
        do {
            let text = try await DocumentSegmentTranslator.translate(
                cell, translator: recording, sourceCode: "en", targetCode: LiveAPI.target)
            verdict = "ADOPTED: \(LiveAPI.show(text))"
        } catch DocumentError.unexpectedAnswer {
            verdict = "REJECTED as not a translation (the cell keeps its English)"
        } catch {
            verdict = "ERROR: \(LiveAPI.redact("\(error)"))"
        }
        report("cell “\(cell)”", recording, [verdict])
        #expect(!recording.exchanges.isEmpty)
    }

    @Test(.enabled(if: LiveAPI.configured), arguments: [
        "Some quick answers that must be translated, not explained.",
        "A paragraph with a single word answer inline: the result was Yes, confirmed.",
        "Closing paragraph, plain text to translate.",
    ])
    func sentence(_ sentence: String) async throws {
        let recording = translator()
        var verdict: String
        do {
            let text = try await DocumentSegmentTranslator.translate(
                sentence, translator: recording, sourceCode: "en", targetCode: LiveAPI.target)
            verdict = "ADOPTED: \(LiveAPI.show(text))"
        } catch DocumentError.unexpectedAnswer {
            verdict = "REJECTED as not a translation"
        } catch {
            verdict = "ERROR: \(LiveAPI.redact("\(error)"))"
        }
        report("sentence", recording, [verdict])
    }

    @Test(.enabled(if: LiveAPI.configured), arguments: [
        ("yn.md", Documents.ynDocument), ("shortcells.md", Documents.shortCellsDocument), ("sample.md (table)", Documents.sampleTableDocument),
        ("lowercase cells", Documents.lowercaseCellsDocument), ("single letters", Documents.lettersDocument),
    ])
    func wholeDocument(_ name: String, _ text: String) async throws {
        let recording = translator()
        let segments = DocumentParser.parse(text, format: .markdown)
        var translations: [Int: String] = [:]
        var failures: [String] = []
        let outcome = try await DocumentTranslationRunner.run(
            segments: segments, translator: recording, sourceCode: "en", targetCode: LiveAPI.target,
            backendIdentity: "live", store: nil, maxConcurrency: 1, retryDelay: 1
        ) { update in
            if let text = update.translation {
                for index in update.indices { translations[index] = text }
            } else if let failure = update.failure {
                failures.append("kept English (\(update.indices.count)×): \(failure)")
            }
        }
        let output = DocumentAssembler.assemble(segments, translations: translations)
        var lines = ["translated \(outcome.translated), failed \(outcome.failed), stopped early: \(outcome.stoppedEarly)"]
        lines += failures.map { LiveAPI.redact($0) }
        lines += ["--- output ---"] + output.split(separator: "\n", omittingEmptySubsequences: false).map { "  " + LiveAPI.show(String($0)) }
        report(name, recording, lines)
        #expect(!recording.exchanges.isEmpty)
    }
}
