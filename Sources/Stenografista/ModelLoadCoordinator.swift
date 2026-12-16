import Foundation

enum ModelLoadCoordinator {
    enum LoadError: Error, CustomStringConvertible {
        case stalled(label: String, seconds: Double)
        case failed(label: String, attempts: Int, underlying: Error)

        var description: String {
            switch self {
            case let .stalled(label, seconds):
                return "Model load '\(label)' stalled — no progress for \(Int(seconds))s (aborted to avoid a hang)."
            case let .failed(label, attempts, underlying):
                return "Model load '\(label)' failed after \(attempts) attempt(s): \(underlying)"
            }
        }
    }

    static func run<T: Sendable>(
        _ label: String,
        stallTimeout: Duration = .seconds(90),
        maxAttempts: Int = 3,
        backoff: Duration = .seconds(2),
        isRetryable: @Sendable (Error) -> Bool = { _ in true },
        operation: @Sendable @escaping (_ heartbeat: @Sendable @escaping () -> Void) async throws -> T
    ) async throws -> T {
        var lastError: Error?
        for attempt in 1...max(1, maxAttempts) {
            do {
                let result = try await runOnce(label: label, stallTimeout: stallTimeout, operation: operation)
                if attempt > 1 {
                    Log.info("[ModelLoad] \(label): succeeded on attempt \(attempt)", tag: "ModelLoad")
                }
                return result
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                Log.info("[ModelLoad] \(label): attempt \(attempt)/\(maxAttempts) failed — \(error)", tag: "ModelLoad")
                guard isRetryable(error) else {
                    throw LoadError.failed(label: label, attempts: attempt, underlying: error)
                }
                if attempt < maxAttempts {
                    try? await Task.sleep(for: backoff)
                }
            }
        }
        throw LoadError.failed(
            label: label, attempts: maxAttempts,
            underlying: lastError ?? LoadError.stalled(label: label, seconds: stallTimeout.seconds))
    }

    private static func runOnce<T: Sendable>(
        label: String,
        stallTimeout: Duration,
        operation: @Sendable @escaping (_ heartbeat: @Sendable @escaping () -> Void) async throws -> T
    ) async throws -> T {
        let beat = Heartbeat()
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation { beat.tick() }
            }
            group.addTask {
                let limit = stallTimeout.seconds
                let poll = min(Duration.seconds(1), stallTimeout)
                while true {
                    try await Task.sleep(for: poll)
                    let idle = beat.secondsSinceLastTick()
                    if idle > limit {
                        throw LoadError.stalled(label: label, seconds: idle)
                    }
                }
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else {
                throw LoadError.stalled(label: label, seconds: stallTimeout.seconds)
            }
            return result
        }
    }
}

/// Monotonic last-progress marker, safe to tick from any thread.
private final class Heartbeat: @unchecked Sendable {
    private let lock = NSLock()
    private var last = DispatchTime.now()

    func tick() {
        lock.withLock { last = DispatchTime.now() }
    }

    func secondsSinceLastTick() -> Double {
        let then = lock.withLock { last }
        return Double(DispatchTime.now().uptimeNanoseconds - then.uptimeNanoseconds) / 1_000_000_000
    }
}

extension Duration {
    var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
