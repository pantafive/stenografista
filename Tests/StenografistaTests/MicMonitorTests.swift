import Foundation
@testable import Stenografista
import Testing

private let zoom = TriggeringApp(bundleID: "us.zoom.xos", name: "zoom.us")

private final class MicUsers: @unchecked Sendable {
    private let lock = NSLock()
    private var apps: [TriggeringApp]
    init(_ apps: [TriggeringApp]) { self.apps = apps }
    var value: [TriggeringApp] {
        get { lock.withLock { apps } }
        set { lock.withLock { apps = newValue } }
    }
}

private func waitFor(_ app: App, _ expected: App.State) async throws {
    let deadline = Date().addingTimeInterval(2)
    while app.state != expected, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
    #expect(app.state == expected)
}

@Test(.timeLimit(.minutes(1))) func bug_recordingStopsWhenTheCallEndsAfterACancelledCountdown() async throws {
    let outputDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: outputDirectory) }
    let config = Config(
        outputDirectory: outputDirectory.path, gracePeriodSeconds: 0.5, debounceSeconds: 60,
        transcriptionEnabled: false, summaryEnabled: false
    )
    let micUsers = MicUsers([zoom])
    let monitor = MicMonitor(config: config, pollInterval: 0.05) { micUsers.value }
    let app = App(config: config, micMonitor: monitor, factory: MockRecordingFactory())
    app.externalAppsUsingMic = { micUsers.value }
    try app.start()
    app.manualStartRecording()
    try await waitFor(app, .recording)
    micUsers.value = []
    try await waitFor(app, .stopping)
    micUsers.value = [zoom]
    app.micMonitorDidDetectActivation()
    try await waitFor(app, .recording)

    micUsers.value = []

    try await waitFor(app, .idle)
}

@Test(.timeLimit(.minutes(1))) func bug_pollTellsTheMonitorThatTheCallUsesTheMicrophone() async throws {
    let monitor = MicMonitor(config: Config(debounceSeconds: 60), pollInterval: 0.05) { [zoom] }
    try monitor.startMonitoring()
    defer { monitor.stopMonitoring() }

    monitor.startDeactivationPolling(callFamilies: [zoom.bundleID]) { nil }

    let deadline = Date().addingTimeInterval(2)
    while !monitor.isActive, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
    #expect(monitor.isActive)
}
