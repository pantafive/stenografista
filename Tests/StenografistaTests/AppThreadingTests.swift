import Foundation
import os
@testable import Stenografista
import Testing

// MARK: - App Threading Safety Tests

@Test func appStateSnapshotContainsConfig() throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = Config(outputDirectory: "/tmp/test-threading")
    let app = App(config: config, micMonitor: monitor, factory: factory)

    var receivedState: AppState?
    app.onStateChange = { state in
        receivedState = state
    }

    try app.start()

    Thread.sleep(forTimeInterval: 0.1)

    #expect(receivedState != nil)
    #expect(receivedState?.config.outputDirectory == "/tmp/test-threading")
    #expect(receivedState?.isMonitoring == true)

    app.stop(waitForTranscription: false)
}

@Test func appStateSnapshotUpdatesOnStateTransition() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = Config()
    let app = App(config: config, micMonitor: monitor, factory: factory)

    var snapshots: [AppState] = []
    app.onStateChange = { state in
        snapshots.append(state)
    }

    try app.start()
    try await Task.sleep(nanoseconds: 50_000_000)

    monitor.simulateActivation()
    try await Task.sleep(nanoseconds: 50_000_000)

    let states = snapshots.map { $0.state }
    #expect(states.contains(.idle))
    #expect(states.contains(.pendingConsent))

    for snapshot in snapshots {
        #expect(!snapshot.config.outputDirectory.isEmpty)
    }

    app.stop(waitForTranscription: false)
}

// swiftlint:disable:next async_without_await unneeded_throws_rethrows - async throws context required by Swift Testing, no await/throw in body
@Test func queueSyncDoesNotDeadlockFromBackgroundThread() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = Config()
    let app = App(config: config, micMonitor: monitor, factory: factory)

    let expectation = DispatchSemaphore(value: 0)
    var readConfig: Config?

    DispatchQueue.global(qos: .userInitiated).async {
        readConfig = app.config
        expectation.signal()
    }

    let result = expectation.wait(timeout: .now() + 2.0)
    #expect(result == .success)
    #expect(readConfig != nil)
}

@Test func settingsStayWholeWhileOtherThreadsReadThem() {
    let directory = "/tmp/test-threading-settings"
    let app = App(config: Config(outputDirectory: directory), micMonitor: MockMicMonitor(), factory: MockRecordingFactory())
    let changes = 20_000
    let wrongReads = OSAllocatedUnfairLock(initialState: 0)

    app.queue.async {
        for change in 1...changes {
            app._config.hostName = "A name long enough for the heap \(change)"
            app._cachedConfig = app._config
        }
    }
    DispatchQueue.concurrentPerform(iterations: 2) { _ in
        for _ in 0..<changes where app.config.outputDirectory != directory {
            wrongReads.withLock { $0 += 1 }
        }
    }
    app.queue.sync { /* wait for the last change */ }

    #expect(wrongReads.withLock { $0 } == 0)
    #expect(app.config.hostName == "A name long enough for the heap \(changes)")
}
