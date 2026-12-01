import Foundation

/// Holds an async result across threads for `runBlocking`; written once before the semaphore signal.
private final class BlockingResultBox<T>: @unchecked Sendable {
    var result: Result<T, Error>?
}

func runBlocking<T>(_ body: @escaping @Sendable () async throws -> T) throws -> T {
    let box = BlockingResultBox<T>()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        do {
            box.result = .success(try await body())
        } catch {
            box.result = .failure(error)
        }
        done.signal()
    }
    done.wait()
    // Set before the signal; always non-nil here
    // swiftlint:disable:next force_unwrapping
    return try box.result!.get()
}
