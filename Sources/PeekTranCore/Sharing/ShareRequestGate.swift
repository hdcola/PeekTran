import Foundation

/// Admission control for the model: at most `maxActive` requests run at once
/// (llama.cpp decodes one at a time, so the default is 1) and at most
/// `maxWaiting` more may queue, each for at most `maxWait`. Anything beyond
/// that is turned away at once, so one busy client cannot pile up unbounded
/// work on this Mac.
public actor RequestGate {
    public enum GateError: Error, Equatable, Sendable {
        case queueFull
        case waitedTooLong
    }

    public struct Snapshot: Equatable, Sendable {
        public var active: Int
        public var queued: Int
    }

    public let maxActive: Int
    public let maxWaiting: Int
    public let maxWait: TimeInterval

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
        let timer: Task<Void, Never>
    }

    private var active = 0
    private var waiters: [Waiter] = []
    private let onChange: (@Sendable (Snapshot) -> Void)?

    public init(maxActive: Int = 1, maxWaiting: Int = 8, maxWait: TimeInterval = 60, onChange: (@Sendable (Snapshot) -> Void)? = nil) {
        self.maxActive = max(1, maxActive)
        self.maxWaiting = max(0, maxWaiting)
        self.maxWait = maxWait
        self.onChange = onChange
    }

    public var snapshot: Snapshot { Snapshot(active: active, queued: waiters.count) }

    /// Returns once a slot is held; the caller must `release()` exactly once.
    public func acquire() async throws {
        if active < maxActive, waiters.isEmpty {
            active += 1
            publish()
            return
        }
        guard waiters.count < maxWaiting else { throw GateError.queueFull }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let wait = maxWait
                let timer = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                    await self?.expire(id)
                }
                waiters.append(Waiter(id: id, continuation: continuation, timer: timer))
                publish()
            }
        } onCancel: {
            Task { await self.abandon(id, with: CancellationError()) }
        }
    }

    public func release() {
        if waiters.isEmpty {
            active = max(0, active - 1)
        } else {
            // The slot passes straight to the longest-waiting request.
            let next = waiters.removeFirst()
            next.timer.cancel()
            next.continuation.resume()
        }
        publish()
    }

    private func expire(_ id: UUID) { abandon(id, with: GateError.waitedTooLong) }

    private func abandon(_ id: UUID, with error: Error) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.timer.cancel()
        waiter.continuation.resume(throwing: error)
        publish()
    }

    private func publish() { onChange?(snapshot) }
}

/// Slows down a source that keeps presenting wrong tokens (guessing). Keyed by
/// source address; a success is not counted, a failure within `window` is.
public struct AuthFailureLimiter: Sendable {
    public let maxFailures: Int
    public let window: TimeInterval
    private var failures: [String: [Date]] = [:]

    public init(maxFailures: Int = 10, window: TimeInterval = 60) {
        self.maxFailures = maxFailures
        self.window = window
    }

    public mutating func isBlocked(_ source: String, now: Date = Date()) -> Bool {
        prune(source, now: now)
        return (failures[source]?.count ?? 0) >= maxFailures
    }

    public mutating func recordFailure(_ source: String, now: Date = Date()) {
        prune(source, now: now)
        failures[source, default: []].append(now)
        // Bounded memory: a flood of distinct sources cannot grow this forever.
        if failures.count > 1024 {
            for key in failures.keys where failures[key]?.last.map({ now.timeIntervalSince($0) > window }) ?? true {
                failures[key] = nil
            }
        }
    }

    private mutating func prune(_ source: String, now: Date) {
        guard var list = failures[source] else { return }
        list.removeAll { now.timeIntervalSince($0) > window }
        failures[source] = list.isEmpty ? nil : list
    }
}
