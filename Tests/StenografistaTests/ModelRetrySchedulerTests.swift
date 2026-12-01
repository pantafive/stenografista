import Foundation
@testable import Stenografista
import Testing

// MARK: - Helpers

private struct TestError: Error {}

private func makeTestScheduler(intervals: [TimeInterval] = [0.1, 0.2, 0.3]) -> ModelRetryScheduler {
    let s = ModelRetryScheduler()
    s.backoffIntervals = intervals
    return s
}

// MARK: - Tests

@Test(.timeLimit(.minutes(1)))
func recordFailure_retryable_schedulesCountdown() async throws {
    let scheduler = makeTestScheduler(intervals: [1.8])
    var retryKinds: [ModelKind] = []
    var tickMessages: [String?] = []

    scheduler.onRetryNeeded = { kind in retryKinds.append(kind) }
    scheduler.onCountdownTick = { msg in tickMessages.append(msg) }

    scheduler.recordFailure(kind: .stt, error: TestError(), retryable: true)

    try await Task.sleep(nanoseconds: 2_800_000_000)

    #expect(retryKinds.contains(.stt))
    #expect(tickMessages.contains { $0 != nil })
}

@Test(.timeLimit(.minutes(1)))
func recordSuccess_resetsBackoff() async throws {
    let scheduler = makeTestScheduler(intervals: [0.1, 0.2, 0.5])
    var retryCount = 0
    scheduler.onRetryNeeded = { _ in retryCount += 1 }

    scheduler.recordFailure(kind: .stt, error: TestError(), retryable: true)
    try await Task.sleep(nanoseconds: 1_800_000_000)
    #expect(retryCount == 1)

    scheduler.recordSuccess(kind: .stt)

    var secondRetryFired = false
    scheduler.onRetryNeeded = { _ in secondRetryFired = true }
    scheduler.recordFailure(kind: .stt, error: TestError(), retryable: true)

    try await Task.sleep(nanoseconds: 1_800_000_000)

    #expect(secondRetryFired, "Backoff should have reset to step 0 after recordSuccess")
}

@Test(.timeLimit(.minutes(1)))
func backoff_escalates() async throws {
    let s2 = ModelRetryScheduler()
    s2.backoffIntervals = [0.05, 1.5, 5.0]

    var stepIntervals: [TimeInterval] = []
    var lastFireTime = Date()
    var fireCount = 0

    s2.onRetryNeeded = { kind in
        let now = Date()
        stepIntervals.append(now.timeIntervalSince(lastFireTime))
        lastFireTime = now
        fireCount += 1
        s2.recordFailure(kind: kind, error: TestError(), retryable: true)
    }

    s2.recordFailure(kind: .stt, error: TestError(), retryable: true)

    try await Task.sleep(nanoseconds: 4_500_000_000)

    #expect(fireCount >= 2, "Expected at least 2 retry fires, got \(fireCount)")

    if stepIntervals.count >= 2 {
        #expect(stepIntervals[1] > stepIntervals[0],
                "Backoff should escalate: first=\(stepIntervals[0]), second=\(stepIntervals[1])")
    }
}

@Test
func nonRetryable_noRetryScheduled() async throws {
    let scheduler = makeTestScheduler(intervals: [0.05])
    var retryFired = false
    var tickMessages: [String?] = []

    scheduler.onRetryNeeded = { _ in retryFired = true }
    scheduler.onCountdownTick = { msg in tickMessages.append(msg) }

    scheduler.recordFailure(kind: .summary, error: TestError(), retryable: false)

    try await Task.sleep(nanoseconds: 200_000_000)

    #expect(!retryFired, "onRetryNeeded must not fire for non-retryable failure")
    #expect(tickMessages.contains { $0 == "Summary model unavailable" },
            "Expected static message, got \(tickMessages)")
}

@Test(.timeLimit(.minutes(1)))
func cancel_stopsCountdown() async throws {
    let scheduler = makeTestScheduler(intervals: [0.2])
    var retryFired = false
    var nilTickReceived = false

    scheduler.onRetryNeeded = { _ in retryFired = true }
    scheduler.onCountdownTick = { msg in
        if msg == nil { nilTickReceived = true }
    }

    scheduler.recordFailure(kind: .stt, error: TestError(), retryable: true)

    try await Task.sleep(nanoseconds: 50_000_000)
    scheduler.cancel(kind: .stt)

    try await Task.sleep(nanoseconds: 300_000_000)

    #expect(!retryFired, "onRetryNeeded must not fire after cancel")
    #expect(nilTickReceived, "onCountdownTick(nil) should be called after cancel")
}

@Test(.timeLimit(.minutes(1)))
func multipleKinds_independent() async throws {
    let scheduler = makeTestScheduler(intervals: [0.1, 0.3])
    var sttRetried = false
    var summaryRetried = false

    scheduler.onRetryNeeded = { kind in
        switch kind {
        case .stt: sttRetried = true
        case .summary: summaryRetried = true
        }
    }

    scheduler.recordFailure(kind: .stt, error: TestError(), retryable: true)
    scheduler.recordFailure(kind: .summary, error: TestError(), retryable: true)

    try await Task.sleep(nanoseconds: 1_800_000_000)

    #expect(sttRetried, "STT retry should have fired")
    #expect(summaryRetried, "Summary retry should have fired")
}

@Test(.timeLimit(.minutes(1)))
func recordFailure_whenTimerAlreadyRunning_noOp() async throws {
    let scheduler = makeTestScheduler(intervals: [0.3])
    var retryCount = 0
    scheduler.onRetryNeeded = { _ in retryCount += 1 }

    let t0 = Date()
    scheduler.recordFailure(kind: .stt, error: TestError(), retryable: true)

    try await Task.sleep(nanoseconds: 50_000_000)
    scheduler.recordFailure(kind: .stt, error: TestError(), retryable: true)

    try await Task.sleep(nanoseconds: 1_800_000_000)

    let elapsed = Date().timeIntervalSince(t0)
    #expect(retryCount == 1, "Only one retry should fire despite two recordFailure calls")
    #expect(elapsed < 2.5, "Timer should not have been reset — elapsed \(elapsed)s")
}

@Test(.timeLimit(.minutes(1)))
func cancelAll_resetsAllState() async throws {
    let scheduler = makeTestScheduler(intervals: [0.2])
    var sttRetried = false
    var summaryRetried = false
    var nilTickReceived = false

    scheduler.onRetryNeeded = { kind in
        switch kind {
        case .stt: sttRetried = true
        case .summary: summaryRetried = true
        }
    }
    scheduler.onCountdownTick = { msg in
        if msg == nil { nilTickReceived = true }
    }

    scheduler.recordFailure(kind: .stt, error: TestError(), retryable: true)
    scheduler.recordFailure(kind: .summary, error: TestError(), retryable: true)

    try await Task.sleep(nanoseconds: 50_000_000)
    scheduler.cancelAll()

    try await Task.sleep(nanoseconds: 300_000_000)

    #expect(!sttRetried, "STT retry must not fire after cancelAll")
    #expect(!summaryRetried, "Summary retry must not fire after cancelAll")
    #expect(nilTickReceived, "onCountdownTick(nil) should be called after cancelAll")
}

@Test
func countdownMessage_formattedCorrectly() {
    let scheduler = ModelRetryScheduler()
    scheduler.backoffIntervals = [3661]

    var receivedMessage: String?
    scheduler.onCountdownTick = { msg in
        if receivedMessage == nil { receivedMessage = msg }
    }

    scheduler.recordFailure(kind: .stt, error: TestError(), retryable: true)

    let start = Date()
    while receivedMessage == nil, Date().timeIntervalSince(start) < 3 {
        Thread.sleep(forTimeInterval: 0.05)
    }

    scheduler.cancelAll()

    if let msg = receivedMessage {
        #expect(msg.hasPrefix("Transcription model unavailable — retrying in "),
                "Message should start with the expected prefix, got: \(msg)")
        let suffix = msg.replacingOccurrences(of: "Transcription model unavailable — retrying in ", with: "")
        let parts = suffix.split(separator: ":")
        #expect(parts.count == 2, "Expected M:SS format, got \(suffix)")
    } else {
        Issue.record("No countdown message was received")
    }
}
