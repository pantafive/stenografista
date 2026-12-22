import Foundation
@testable import Stenografista
import Testing

private let slackHelper = TriggeringApp(bundleID: "com.tinyspeck.slackmacgap.helper", name: "Slack")
private let dictation = TriggeringApp(bundleID: "com.pais.handy", name: "Handy")
private let zoom = TriggeringApp(bundleID: "us.zoom.xos", name: "zoom.us")

@Test func callFamiliesCoverEveryMicHolderAtStart() {
    let families = CallApps.families(triggering: slackHelper, holders: [slackHelper, zoom], excluding: [])
    #expect(families == ["com.tinyspeck.slackmacgap", "us.zoom.xos"])
}

@Test func callFamiliesSkipBlacklistedApps() {
    let families = CallApps.families(triggering: nil, holders: [slackHelper, dictation], excluding: ["com.pais.handy"])
    #expect(families == ["com.tinyspeck.slackmacgap"])
}

@Test func onlyCallAppsHoldTheRecording() {
    let otherSlackProcess = TriggeringApp(bundleID: "com.tinyspeck.slackmacgap", name: "Slack")
    let held = CallApps.holding([dictation, otherSlackProcess], families: ["com.tinyspeck.slackmacgap"])
    #expect(held.map(\.bundleID) == ["com.tinyspeck.slackmacgap"])
    #expect(CallApps.holding([dictation], families: ["com.tinyspeck.slackmacgap"]).isEmpty)
}

@Test func withoutKnownCallAppsEveryMicUserHoldsTheRecording() {
    #expect(CallApps.holding([dictation], families: []).map(\.bundleID) == ["com.pais.handy"])
}

// MARK: - App wiring

private func startSlackCall(_ micUsers: @escaping () -> [TriggeringApp]) async throws -> (App, MockMicMonitor, MockRecordingFactory) {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let app = App(
        config: Config(gracePeriodSeconds: 1.0, debounceSeconds: 0, transcriptionEnabled: false, summaryEnabled: false,
                       consentTimeoutSeconds: 60),
        micMonitor: monitor, factory: factory
    )
    app.externalAppsUsingMic = micUsers
    try app.start()
    monitor.simulateActivation()
    try await waitFor(app, .pendingConsent)
    app.approveRecording(triggeringApp: slackHelper)
    try await waitFor(app, .recording)
    return (app, monitor, factory)
}

private func waitFor(_ app: App, _ expected: App.State) async throws {
    let deadline = Date().addingTimeInterval(2)
    while app.state != expected, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
    #expect(app.state == expected)
}

@Test(.timeLimit(.minutes(1))) func pollingWatchesOnlyTheCallApps() async throws {
    let (_, monitor, factory) = try await startSlackCall { [slackHelper, dictation] }
    #expect(monitor.pollingCallFamilies == ["com.pais.handy", "com.tinyspeck.slackmacgap"])
    #expect(factory.lastCapture?.callAppFamilies == ["com.pais.handy", "com.tinyspeck.slackmacgap"])
}

@Test(.timeLimit(.minutes(1))) func anotherAppTakingTheMicAtCallEndDoesNotKeepRecording() async throws {
    let micUsers = LockedApps([slackHelper])
    let (app, monitor, factory) = try await startSlackCall { micUsers.value }

    micUsers.value = [zoom]
    monitor.simulateDeactivation()
    try await waitFor(app, .stopping)
    monitor.simulateActivation()

    try await waitFor(app, .idle)
    #expect(factory.lastSession?.stopCallCount == 1)
}

@Test(.timeLimit(.minutes(1))) func theCallAppTakingTheMicBackKeepsRecording() async throws {
    let (app, monitor, factory) = try await startSlackCall { [slackHelper] }

    monitor.simulateDeactivation()
    try await waitFor(app, .stopping)
    monitor.simulateActivation()

    try await waitFor(app, .recording)
    #expect(factory.lastSession?.stopCallCount == 0)
}

@Test(.timeLimit(.minutes(1))) func bug_deviceSwitchKeepsRecordingUntilTheCallEnds() async throws {
    let micUsers = LockedApps([slackHelper])
    let (app, monitor, factory) = try await startSlackCall { micUsers.value }

    monitor.simulateDeactivation()
    try await waitFor(app, .stopping)
    try await waitFor(app, .recording)
    #expect(factory.lastSession?.stopCallCount == 0)

    micUsers.value = [dictation]
    monitor.simulateDeactivation()
    try await waitFor(app, .idle)
    #expect(factory.lastSession?.stopCallCount == 1)
}

private final class LockedApps: @unchecked Sendable {
    private let lock = NSLock()
    private var apps: [TriggeringApp]
    init(_ apps: [TriggeringApp]) { self.apps = apps }
    var value: [TriggeringApp] {
        get { lock.withLock { apps } }
        set { lock.withLock { apps = newValue } }
    }
}
