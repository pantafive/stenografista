import Foundation
import os
@testable import Stenografista
import Testing

// MARK: - ErrorReporter Tests

@Suite("ErrorReporter")
struct ErrorReporterTests {
    private func makeReporter() -> ErrorReporter {
        let reporter = ErrorReporter()
        reporter.notificationsEnabled = false
        return reporter
    }

    @Test(.timeLimit(.minutes(1))) func reportAddsErrorToActiveErrors() async throws {
        let reporter = makeReporter()
        reporter.report(.transcriptionFailed, message: "STT broke")
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(reporter.errorCount == 1)
        let errors = reporter.activeErrors
        #expect(errors.count == 1)
        #expect(errors[0].kind == .transcriptionFailed)
        #expect(errors[0].message == "STT broke")
    }

    @Test(.timeLimit(.minutes(1))) func reportSameKindTwiceReplacesNotDuplicates() async throws {
        let reporter = makeReporter()
        reporter.report(.mergeFailed, message: "first")
        try await Task.sleep(nanoseconds: 50_000_000)
        reporter.report(.mergeFailed, message: "second")
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(reporter.errorCount == 1)
        #expect(reporter.activeErrors[0].message == "second")
    }

    @Test(.timeLimit(.minutes(1))) func resolveRemovesError() async throws {
        let reporter = makeReporter()
        reporter.report(.summarizationFailed, message: "LLM error")
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(reporter.errorCount == 1)

        reporter.resolve(.summarizationFailed)
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(reporter.errorCount == 0)
        #expect(reporter.activeErrors.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func resolveNonExistentKindDoesNotCrash() async throws {
        let reporter = makeReporter()
        reporter.resolve(.insufficientMemory)
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(reporter.errorCount == 0)
    }

    @Test(.timeLimit(.minutes(1))) func resolveAllClearsEverything() async throws {
        let reporter = makeReporter()
        reporter.report(.transcriptionFailed, message: "a")
        reporter.report(.mergeFailed, message: "b")
        reporter.report(.modelDownloadFailed, message: "c")
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(reporter.errorCount == 3)

        reporter.resolveAll()
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(reporter.errorCount == 0)
        #expect(reporter.activeErrors.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func resolveAndReReportAllowsReNotification() async throws {
        let reporter = makeReporter()
        reporter.report(.transcriptionFailed, message: "first")
        try await Task.sleep(nanoseconds: 50_000_000)
        reporter.resolve(.transcriptionFailed)
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(reporter.errorCount == 0)

        reporter.report(.transcriptionFailed, message: "second")
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(reporter.errorCount == 1)
        #expect(reporter.activeErrors[0].message == "second")
    }

    @Test(.timeLimit(.minutes(1))) func onChangeFiresOnReport() async throws {
        let reporter = makeReporter()
        var callCount = 0
        reporter.onChange = { callCount += 1 }

        reporter.report(.transcriptionFailed, message: "test")
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(callCount == 1)
    }

    @Test(.timeLimit(.minutes(1))) func onChangeFiresOnResolve() async throws {
        let reporter = makeReporter()
        reporter.report(.mergeFailed, message: "test")
        try await Task.sleep(nanoseconds: 50_000_000)

        var callCount = 0
        reporter.onChange = { callCount += 1 }

        reporter.resolve(.mergeFailed)
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(callCount == 1)
    }

    @Test(.timeLimit(.minutes(1))) func activeErrorsSortedNewestFirst() async throws {
        let reporter = makeReporter()
        reporter.report(.transcriptionFailed, message: "first")
        try await Task.sleep(nanoseconds: 20_000_000)
        reporter.report(.mergeFailed, message: "second")
        try await Task.sleep(nanoseconds: 20_000_000)
        reporter.report(.modelDownloadFailed, message: "third")
        try await Task.sleep(nanoseconds: 50_000_000)

        let errors = reporter.activeErrors
        #expect(errors.count == 3)
        #expect(errors[0].kind == .modelDownloadFailed)
        #expect(errors[1].kind == .mergeFailed)
        #expect(errors[2].kind == .transcriptionFailed)
    }

    @Test(.timeLimit(.minutes(1))) func concurrentReportResolveDoesNotCrash() async throws {
        let reporter = makeReporter()
        let kinds: [AppErrorKind] = [
            .transcriptionFailed, .summarizationFailed, .mergeFailed,
            .modelDownloadFailed, .insufficientMemory
        ]

        await withTaskGroup(of: Void.self) { group in
            for i in 0..<100 {
                group.addTask {
                    let kind = kinds[i % kinds.count]
                    reporter.report(kind, message: "msg \(i)")
                }
                group.addTask {
                    let kind = kinds[i % kinds.count]
                    reporter.resolve(kind)
                }
            }
        }

        try await Task.sleep(nanoseconds: 100_000_000)
        _ = reporter.activeErrors
        _ = reporter.errorCount
    }

    @Test(.timeLimit(.minutes(1))) func otherThreadsSeeAnActiveErrorOnceWhileTheListChanges() async throws {
        let reporter = makeReporter()
        reporter.report(.microphoneMissing, message: "Check the microphone.")
        while reporter.errorCount == 0 { try await Task.sleep(nanoseconds: 1_000_000) }
        let wrongReads = OSAllocatedUnfairLock(initialState: 0)

        for _ in 0..<1_500 {
            reporter.report(.recordingNotSaved, message: "The disk may be full.")
            reporter.resolve(.recordingNotSaved)
        }
        DispatchQueue.concurrentPerform(iterations: 2) { _ in
            for _ in 0..<300_000 where !(1...2).contains(reporter.activeErrors.count) {
                wrongReads.withLock { $0 += 1 }
            }
        }

        #expect(wrongReads.withLock { $0 } == 0)
        #expect(reporter.activeErrors.filter { $0.kind == .microphoneMissing }.count == 1)
    }

    @Test(.timeLimit(.minutes(1))) func resolveNonExistentDoesNotFireOnChange() async throws {
        let reporter = makeReporter()
        var called = false
        reporter.onChange = { called = true }

        reporter.resolve(.missingPermissions)
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(!called)
    }

    @Test(.timeLimit(.minutes(1))) func resolveAllOnEmptyDoesNotFireOnChange() async throws {
        let reporter = makeReporter()
        var called = false
        reporter.onChange = { called = true }

        reporter.resolveAll()
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(!called)
    }

    @Test(.timeLimit(.minutes(1))) func hintIsStored() async throws {
        let reporter = makeReporter()
        reporter.report(.missingPermissions, message: "No mic access", hint: "Go to System Settings")
        try await Task.sleep(nanoseconds: 50_000_000)

        let errors = reporter.activeErrors
        #expect(errors[0].hint == "Go to System Settings")
    }
}
