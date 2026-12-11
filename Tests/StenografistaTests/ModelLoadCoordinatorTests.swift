import Foundation
import Testing

@testable import Stenografista

struct ModelLoadCoordinatorTests {
    @Test func returnsResultOfASuccessfulLoad() async throws {
        let value = try await ModelLoadCoordinator.run("ok", stallTimeout: .seconds(2)) { _ in 42 }
        #expect(value == 42)
    }

    @Test func abortsAStalledLoadInsteadOfHanging() async throws {
        let start = Date()
        await #expect(throws: ModelLoadCoordinator.LoadError.self) {
            try await ModelLoadCoordinator.run(
                "stall", stallTimeout: .milliseconds(300), maxAttempts: 1
            ) { _ in
                try await Task.sleep(for: .seconds(30))
                return 0
            }
        }
        #expect(Date().timeIntervalSince(start) < 5)
    }

    @Test func retriesTransientFailureThenSucceeds() async throws {
        let attempts = Counter()
        let value = try await ModelLoadCoordinator.run(
            "retry", stallTimeout: .seconds(2), maxAttempts: 3, backoff: .milliseconds(10)
        ) { _ in
            if attempts.increment() < 2 { throw TestError.transient }
            return 7
        }
        #expect(value == 7)
        #expect(attempts.value == 2)
    }

    @Test func givesUpAfterMaxAttempts() async throws {
        let attempts = Counter()
        await #expect(throws: ModelLoadCoordinator.LoadError.self) {
            try await ModelLoadCoordinator.run(
                "fail", stallTimeout: .seconds(2), maxAttempts: 3, backoff: .milliseconds(10)
            ) { _ in
                _ = attempts.increment()
                throw TestError.transient
            }
        }
        #expect(attempts.value == 3)
    }

    @Test func stopsAtTheFirstNonRetryableFailure() async throws {
        let attempts = Counter()
        await #expect(throws: ModelLoadCoordinator.LoadError.self) {
            try await ModelLoadCoordinator.run(
                "disk-full", stallTimeout: .seconds(2), maxAttempts: 3, backoff: .milliseconds(10),
                isRetryable: { _ in false },
                operation: { _ in
                    _ = attempts.increment()
                    throw TestError.transient
                }
            )
        }
        #expect(attempts.value == 1)
    }

    @Test func progressiveLoadIsNotKilledByStallTimeout() async throws {
        let value = try await ModelLoadCoordinator.run(
            "slow-progress", stallTimeout: .milliseconds(300), maxAttempts: 1
        ) { heartbeat in
            for _ in 0..<8 {
                try await Task.sleep(for: .milliseconds(100))
                heartbeat()
            }
            return 99
        }
        #expect(value == 99)
    }
}

private enum TestError: Error { case transient }

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() -> Int { lock.withLock { count += 1; return count } }
    var value: Int { lock.withLock { count } }
}
