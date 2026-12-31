import Foundation

/// Translates the translatable segments of a document through one backend,
/// in document order, with bounded concurrency.
///
/// Like `TableTranslationRunner`: structure never depends on the model (each
/// segment is its own request); a segment that fails keeps its original text
/// and the next ones are still tried; a backend that is dead (no model, no
/// network) fails every segment the same way, so after
/// `maximumConsecutiveFailures` backend errors in a row the run stops, keeping
/// what it has. A segment rejected by the checks on its answer does not count.
/// Finished segments go into the `DocumentJobStore` as they complete, so a run
/// that is cancelled or killed can be continued.
public enum DocumentTranslationRunner {
    public static let maximumConsecutiveFailures = 3
    /// Retries for a busy or briefly unreachable service (429, timeouts, 5xx).
    public static let maximumRetries = 2

    public struct Outcome: Equatable, Sendable {
        public var translated = 0
        public var fromCache = 0
        public var failed = 0
        /// Not attempted because the run stopped early.
        public var skipped = 0
        public var firstFailure: String?
        public var stoppedEarly: Bool { skipped > 0 }
    }

    public struct Update: Sendable {
        /// Indices of the segments this update is about (equal texts finish together).
        public let indices: [Int]
        public let translation: String?
        public let fromCache: Bool
        public let failure: String?
    }

    /// `onUpdate` is called on the main actor once per distinct text, in
    /// completion order. Throws `CancellationError` when cancelled.
    /// `beforeEach` runs before each request — the app uses it to let an
    /// interactive translation go first.
    @MainActor
    public static func run(
        segments: [DocumentSegment], translator: TextTranslator, sourceCode: String?, targetCode: String,
        backendIdentity: String, store: DocumentJobStore?, maxConcurrency: Int = 1,
        retryDelay: TimeInterval = 2, beforeEach: (@Sendable () async -> Void)? = nil,
        onUpdate: (Update) -> Void
    ) async throws -> Outcome {
        var outcome = Outcome()

        // Distinct texts, in order of first appearance, each with every position it fills.
        var order: [String] = []
        var positions: [String: [Int]] = [:]
        for (index, segment) in segments.enumerated() where segment.isTranslatable {
            if positions[segment.body] == nil { order.append(segment.body) }
            positions[segment.body, default: []].append(index)
        }

        var pending: [String] = []
        for body in order {
            let key = DocumentJobStore.key(body: body, sourceCode: sourceCode, targetCode: targetCode, backend: backendIdentity)
            if let cached = store?.lookup(key) {
                outcome.fromCache += positions[body]!.count
                onUpdate(Update(indices: positions[body]!, translation: cached, fromCache: true, failure: nil))
            } else {
                pending.append(body)
            }
        }

        var consecutiveFailures = 0
        var next = 0
        var stopped = false
        try await withThrowingTaskGroup(of: (String, Result<String, Error>).self) { group in
            var inFlight = 0
            func launch() {
                while !stopped, next < pending.count, inFlight < max(1, maxConcurrency) {
                    let body = pending[next]
                    next += 1
                    group.addTask {
                        await beforeEach?()
                        do {
                            let text = try await translateWithRetries(
                                body, translator: translator, sourceCode: sourceCode, targetCode: targetCode, retryDelay: retryDelay)
                            return (body, .success(text))
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            if Task.isCancelled { throw CancellationError() }
                            return (body, .failure(error))
                        }
                    }
                    inFlight += 1
                }
            }
            launch()
            while let (body, result) = try await group.next() {
                inFlight -= 1
                let indices = positions[body]!
                switch result {
                case .success(let text):
                    consecutiveFailures = 0
                    outcome.translated += indices.count
                    store?.store(
                        key: DocumentJobStore.key(body: body, sourceCode: sourceCode, targetCode: targetCode, backend: backendIdentity),
                        translation: text)
                    onUpdate(Update(indices: indices, translation: text, fromCache: false, failure: nil))
                case .failure(let error):
                    // The backend answering, but with something that is not a translation
                    // (`DocumentError`), says nothing about the backend being dead: that
                    // paragraph keeps its original text and the run goes on.
                    if !(error is DocumentError) { consecutiveFailures += 1 }
                    let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    if outcome.firstFailure == nil { outcome.firstFailure = message }
                    outcome.failed += indices.count
                    onUpdate(Update(indices: indices, translation: nil, fromCache: false, failure: message))
                    if consecutiveFailures >= maximumConsecutiveFailures { stopped = true }
                }
                launch()
            }
        }
        if next < pending.count {
            outcome.skipped = pending[next...].reduce(0) { $0 + positions[$1]!.count }
        }
        return outcome
    }

    private static func translateWithRetries(
        _ body: String, translator: TextTranslator, sourceCode: String?, targetCode: String, retryDelay: TimeInterval
    ) async throws -> String {
        // The paragraph as it is first (best context). When the answer changed a link, URL or
        // code span, or is not a translation, with link syntax cut out of what the backend
        // gets, then with code spans and URLs cut out as well. A paragraph with nothing to cut
        // out is asked a second time in the same way.
        var modes: [DocumentSegmentTranslator.Mode] = [.whole]
        let split = InlineMarkdown.split(body)
        if split.contains(where: { if case .syntax = $0 { return true } else { return false } }) { modes.append(.split) }
        if InlineMarkdown.split(body, strict: true) != split { modes.append(.strict) }
        if modes.count == 1 { modes.append(.whole) }

        var modeIndex = 0
        var transientRetries = 0
        var rejection = DocumentError.protectedTextChanged
        while modeIndex < modes.count {
            try Task.checkCancellation()
            do {
                let text = try await DocumentSegmentTranslator.translate(
                    body, translator: translator, sourceCode: sourceCode, targetCode: targetCode, mode: modes[modeIndex])
                if DocumentSegmentTranslator.preservesProtectedText(source: body, translation: text) { return text }
                rejection = .protectedTextChanged
                modeIndex += 1
            } catch DocumentError.unexpectedAnswer {
                rejection = .unexpectedAnswer
                modeIndex += 1
            } catch let error as TranslationError where isTransient(error) && transientRetries < maximumRetries {
                transientRetries += 1
                try await Task.sleep(nanoseconds: UInt64(retryDelay * Double(transientRetries) * 1_000_000_000))
            }
        }
        throw rejection
    }

    private static func isTransient(_ error: TranslationError) -> Bool {
        switch error {
        case .http(let code): return code == 429 || code >= 500
        case .timeout, .network: return true
        default: return false
        }
    }
}
