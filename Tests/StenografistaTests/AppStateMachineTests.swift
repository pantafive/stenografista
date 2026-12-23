import Foundation
@testable import Stenografista
import Testing

// MARK: - Helpers

private func makeConfig(gracePeriodSeconds: Double = 0.1, debounceSeconds: Double = 0.0, consentTimeoutSeconds: Double = 60.0) -> Config {
    return Config(
        gracePeriodSeconds: gracePeriodSeconds,
        debounceSeconds: debounceSeconds,
        transcriptionEnabled: false,
        summaryEnabled: false,
        consentTimeoutSeconds: consentTimeoutSeconds
    )
}

private func awaitState(_ app: App, _ expected: App.State, timeout: TimeInterval = 2.0) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while app.state != expected, Date() < deadline {
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(app.state == expected)
}

// MARK: - State Transition Tests

@Test func appStartsInIdleState() {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = makeConfig()
    let app = App(config: config, micMonitor: monitor, factory: factory)

    #expect(app.state == .idle)
}

@Test(.timeLimit(.minutes(1))) func micActivationEntersPendingConsent() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = makeConfig()
    let app = App(config: config, micMonitor: monitor, factory: factory)

    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)

    #expect(factory.makeSessionCallCount == 0)
}

@Test(.timeLimit(.minutes(1))) func approveRecordingStartsRecording() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = makeConfig()
    let app = App(config: config, micMonitor: monitor, factory: factory)

    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)

    app.approveRecording()
    try await awaitState(app, .recording)

    #expect(factory.makeSessionCallCount == 1)
    #expect(app.recordingConfirmed)
}

@Test(.timeLimit(.minutes(1))) func cancelPendingConsentReturnsToIdle() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = makeConfig()
    let app = App(config: config, micMonitor: monitor, factory: factory)

    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)

    app.cancelPendingConsent()
    try await awaitState(app, .idle)

    #expect(factory.makeSessionCallCount == 0)
}

@Test(.timeLimit(.minutes(1))) func micDeactivationDuringPendingConsentCancelsConsent() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = makeConfig()
    let app = App(config: config, micMonitor: monitor, factory: factory)

    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)

    monitor.simulateDeactivation()
    try await awaitState(app, .idle)

    #expect(factory.makeSessionCallCount == 0)
}

@Test(.timeLimit(.minutes(1))) func recordingTransitionsToStoppingOnDeactivation() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = makeConfig(gracePeriodSeconds: 1.0)
    let app = App(config: config, micMonitor: monitor, factory: factory)

    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)

    app.approveRecording()
    try await awaitState(app, .recording)

    monitor.simulateDeactivation()
    try await awaitState(app, .stopping)
}

@Test(.timeLimit(.minutes(1))) func recordingTransitionsToIdleAfterGracePeriod() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = makeConfig(gracePeriodSeconds: 0.1)
    let app = App(config: config, micMonitor: monitor, factory: factory)
    app.externalAppsUsingMic = { [] }

    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)
    app.approveRecording()
    try await awaitState(app, .recording)
    #expect(app.recordingConfirmed)

    monitor.simulateDeactivation()

    try await awaitState(app, .idle)

    #expect(factory.lastSession?.stopCallCount == 1)
    #expect(factory.lastSession?.mergeCallCount == 1)
}

@Test(.timeLimit(.minutes(1))) func gracePeriodCancellationOnReactivation() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = makeConfig(gracePeriodSeconds: 1.0)
    let app = App(config: config, micMonitor: monitor, factory: factory)
    app.externalAppsUsingMic = { [TriggeringApp(bundleID: "us.zoom.xos", name: "zoom.us")] }

    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)
    app.approveRecording()
    try await awaitState(app, .recording)

    monitor.simulateDeactivation()
    try await awaitState(app, .stopping)

    monitor.simulateActivation()

    try await awaitState(app, .recording)
    #expect(factory.lastSession?.stopCallCount == 0)
}

@Test(.timeLimit(.minutes(1))) func gracePeriodNotCancelledBySelfTriggeredActivation() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = makeConfig(gracePeriodSeconds: 1.0)
    let app = App(config: config, micMonitor: monitor, factory: factory)
    app.externalAppsUsingMic = { [] }

    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)
    app.approveRecording()
    try await awaitState(app, .recording)

    monitor.simulateDeactivation()
    try await awaitState(app, .stopping)

    monitor.simulateActivation()

    try await awaitState(app, .stopping)
}

@Test(.timeLimit(.minutes(1))) func gracePeriodNotCancelledByAlwaysOnMicMonitor() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = makeConfig(gracePeriodSeconds: 1.0)
    let app = App(config: config, micMonitor: monitor, factory: factory)
    app.externalAppsUsingMic = {
        AudioProcessQuery.excludingMicMonitors([TriggeringApp(bundleID: "dev.pantafive.fader", name: "Fader")])
    }

    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)
    app.approveRecording()
    try await awaitState(app, .recording)

    monitor.simulateDeactivation()
    try await awaitState(app, .stopping)

    monitor.simulateActivation()

    try await awaitState(app, .stopping)
}

@Test(.timeLimit(.minutes(1))) func doubleActivationIsNoOp() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = makeConfig()
    let app = App(config: config, micMonitor: monitor, factory: factory)

    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)

    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)

    #expect(factory.makeSessionCallCount == 0)
}

@Test(.timeLimit(.minutes(1))) func appStopCleansUpRecording() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = makeConfig(gracePeriodSeconds: 1.0)
    let app = App(config: config, micMonitor: monitor, factory: factory)

    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)
    app.approveRecording()
    try await awaitState(app, .recording)

    app.stop()

    #expect(app.state == .idle)
    #expect(!monitor.isMonitoring)
    #expect(factory.lastSession?.stopCallCount == 1)
}

@Test(.timeLimit(.minutes(1))) func appStopCancelsPendingConsent() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = makeConfig()
    let app = App(config: config, micMonitor: monitor, factory: factory)

    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)

    app.stop()

    #expect(app.state == .idle)
    #expect(!monitor.isMonitoring)
    #expect(factory.makeSessionCallCount == 0)
}

@Test(.timeLimit(.minutes(1))) func sessionCreationFailureReturnsToIdle() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    factory.shouldThrowOnMakeSession = true
    let config = makeConfig()
    let app = App(config: config, micMonitor: monitor, factory: factory)

    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)

    app.approveRecording()
    try await awaitState(app, .idle)
}

@Test(.timeLimit(.minutes(1))) func deactivationWhileIdleIsIgnored() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = makeConfig()
    let app = App(config: config, micMonitor: monitor, factory: factory)

    try app.start()
    monitor.simulateDeactivation()
    try await awaitState(app, .idle)
}

@Test(.timeLimit(.minutes(1))) func approveRecordingWhileNotPendingIsNoOp() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = makeConfig()
    let app = App(config: config, micMonitor: monitor, factory: factory)

    try app.start()
    #expect(app.state == .idle)

    app.approveRecording()
    try await awaitState(app, .idle)
    #expect(factory.makeSessionCallCount == 0)
}

@Test(.timeLimit(.minutes(1))) func discardRecordingStillWorks() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = makeConfig(gracePeriodSeconds: 1.0)
    let app = App(config: config, micMonitor: monitor, factory: factory)

    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)
    app.approveRecording()
    try await awaitState(app, .recording)
    #expect(app.recordingConfirmed)

    app.discardRecording()
    try await awaitState(app, .idle)

    #expect(factory.lastSession?.mergeCallCount == 0)
}

// MARK: - Recording Problems

@Test(.timeLimit(.minutes(1))) func bug_failedCallAudioCostsNeitherTheMicrophoneNorTheNextRecording() async throws {
    let factory = MockRecordingFactory()
    factory.shouldThrowCaptureOnStart = true
    let app = App(config: makeConfig(), micMonitor: MockMicMonitor(), factory: factory)
    try app.start()

    app.manualStartRecording()
    try await awaitState(app, .recording)
    try await Task.sleep(nanoseconds: 100_000_000)

    #expect(app.state == .recording)
    #expect(factory.lastMicRecorder?.stopCallCount == 0)

    app.stopRecording()
    try await awaitState(app, .idle)
    app.manualStartRecording()
    try await awaitState(app, .recording)

    #expect(factory.makeCaptureCallCount == 2)
}

@Test(.timeLimit(.minutes(1))) func bug_userIsToldThatTheRecordingDidNotStart() async throws {
    let factory = MockRecordingFactory()
    factory.shouldThrowOnMakeSession = true
    let reporter = MockErrorReporter()
    let app = App(config: makeConfig(), micMonitor: MockMicMonitor(), factory: factory, errorReporter: reporter)
    try app.start()

    app.manualStartRecording()
    try await awaitState(app, .idle)

    #expect(reporter.reportedErrors.map(\.0) == [.outputDirectoryInaccessible])
}

@Test(.timeLimit(.minutes(1))) func bug_userIsToldWhatIsMissingDuringTheRecording() async throws {
    let factory = MockRecordingFactory()
    let reporter = MockErrorReporter()
    let app = App(config: makeConfig(), micMonitor: MockMicMonitor(), factory: factory, errorReporter: reporter)
    try app.start()
    app.manualStartRecording()
    try await awaitState(app, .recording)

    factory.lastSession?.onProblemsChange?([.callAudioMissing])

    #expect(app.state == .recording)
    #expect(reporter.reportedErrors.map(\.0) == [.callAudioMissing])
}

@Test(.timeLimit(.minutes(1))) func recordingProblemsEndWithTheRecording() async throws {
    let factory = MockRecordingFactory()
    let reporter = MockErrorReporter()
    let app = App(config: makeConfig(), micMonitor: MockMicMonitor(), factory: factory, errorReporter: reporter)
    try app.start()
    app.manualStartRecording()
    try await awaitState(app, .recording)
    let session = factory.lastSession

    app.stopRecording()
    try await awaitState(app, .idle)
    session?.onProblemsChange?([.callAudioMissing])

    #expect(app.state == .idle)
    #expect(reporter.reportedErrors.isEmpty)
    #expect(Set(reporter.resolvedKinds).isSuperset(of: RecordingWatch.advice.keys))
}

@Test(.timeLimit(.minutes(1))) func recordingExpectsCallAudioOnlyWhileTheCallPlays() async throws {
    let factory = MockRecordingFactory()
    let app = App(config: makeConfig(), micMonitor: MockMicMonitor(), factory: factory)
    try app.start()
    app.manualStartRecording()
    try await awaitState(app, .recording)

    factory.lastCapture?.expectsAudio = false

    #expect(factory.lastSession?.expectsCallAudio() == false)
}

// MARK: - Suppression Tests

@Test(.timeLimit(.minutes(1))) func discardSuppressesReactivationWhileMicStaysActive() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = makeConfig()
    let app = App(config: config, micMonitor: monitor, factory: factory)

    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)
    app.approveRecording()
    try await awaitState(app, .recording)

    app.discardRecording()
    try await awaitState(app, .idle)

    monitor.simulateActivation()

    try await awaitState(app, .idle)
    #expect(factory.makeSessionCallCount == 1)
}

@Test(.timeLimit(.minutes(1))) func suppressionClearedAfterMicDeactivatesAndReactivates() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = makeConfig()
    let app = App(config: config, micMonitor: monitor, factory: factory)

    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)
    app.approveRecording()
    try await awaitState(app, .recording)

    app.discardRecording()
    try await awaitState(app, .idle)

    monitor.simulateDeactivation()
    monitor.simulateActivation()

    try await awaitState(app, .pendingConsent)
}

@Test(.timeLimit(.minutes(1))) func cancelPendingConsentSuppressesReactivation() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = makeConfig()
    let app = App(config: config, micMonitor: monitor, factory: factory)

    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)

    app.cancelPendingConsent()
    try await awaitState(app, .idle)

    monitor.simulateActivation()
    try await awaitState(app, .idle)
}

@Test(.timeLimit(.minutes(1))) func suppressionClearedAfterMicCyclesInConsentMode() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = makeConfig()
    let app = App(config: config, micMonitor: monitor, factory: factory)

    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)
    app.cancelPendingConsent()
    try await awaitState(app, .idle)

    monitor.simulateDeactivation()
    monitor.simulateActivation()

    try await awaitState(app, .pendingConsent)
}

// MARK: - Manual Start Tests

@Test(.timeLimit(.minutes(1))) func manualStartFromIdleStartsRecording() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = makeConfig()
    let app = App(config: config, micMonitor: monitor, factory: factory)

    try app.start()
    app.manualStartRecording()
    try await awaitState(app, .recording)

    #expect(factory.makeSessionCallCount == 1)
    #expect(app.recordingConfirmed)
}

@Test(.timeLimit(.minutes(1))) func manualStartFromPendingConsentStartsRecording() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = makeConfig()
    let app = App(config: config, micMonitor: monitor, factory: factory)

    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)

    app.manualStartRecording()
    try await awaitState(app, .recording)

    #expect(factory.makeSessionCallCount == 1)
}

@Test(.timeLimit(.minutes(1))) func manualStartClearsSuppressRecording() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = makeConfig()
    let app = App(config: config, micMonitor: monitor, factory: factory)

    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)

    app.cancelPendingConsent()
    try await awaitState(app, .idle)

    app.manualStartRecording()
    try await awaitState(app, .recording)

    #expect(factory.makeSessionCallCount == 1)
}

@Test(.timeLimit(.minutes(1))) func manualStartFromIdleNotMonitoringIsNoOp() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = makeConfig()
    let app = App(config: config, micMonitor: monitor, factory: factory)

    app.manualStartRecording()
    try await awaitState(app, .idle)
    #expect(factory.makeSessionCallCount == 0)
}

@Test(.timeLimit(.minutes(1))) func manualStartDuringRecordingIsNoOp() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let config = makeConfig(gracePeriodSeconds: 1.0)
    let app = App(config: config, micMonitor: monitor, factory: factory)

    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)
    app.approveRecording()
    try await awaitState(app, .recording)

    app.manualStartRecording()
    try await awaitState(app, .recording)

    #expect(factory.makeSessionCallCount == 1)
}

// MARK: - Recording that runs until stopped

private func startManualRecording(
    micApps: [TriggeringApp]
) async throws -> (app: App, monitor: MockMicMonitor, factory: MockRecordingFactory) {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let app = App(config: makeConfig(), micMonitor: monitor, factory: factory)
    app.externalAppsUsingMic = { micApps }
    try app.start()
    app.manualStartRecording()
    try await awaitState(app, .recording)
    return (app, monitor, factory)
}

private func snapshot(_ app: App) -> AppState {
    app.queue.sync { app.buildStateSnapshot() }
}

@Test(.timeLimit(.minutes(1))) func manualStartWithoutACallRecordsUntilStopped() async throws {
    let (app, monitor, _) = try await startManualRecording(micApps: [])
    #expect(snapshot(app).isRecordingUntilStopped)
    #expect(monitor.callWatchStarted)
    #expect(!monitor.deactivationPollingStarted)

    app.stopRecording()
    try await awaitState(app, .idle)
    #expect(!snapshot(app).isRecordingUntilStopped)
}

@Test(.timeLimit(.minutes(1))) func manualStartDuringACallStopsWithTheCall() async throws {
    let zoom = TriggeringApp(bundleID: "us.zoom.xos", name: "zoom.us")
    let (app, monitor, factory) = try await startManualRecording(micApps: [zoom])
    #expect(!snapshot(app).isRecordingUntilStopped)
    #expect(monitor.deactivationPollingStarted)
    #expect(!monitor.callWatchStarted)

    app.queue.sync { app.externalAppsUsingMic = { [] } }
    monitor.simulateDeactivation()
    try await awaitState(app, .idle)
    #expect(factory.lastSession?.stopCallCount == 1)
}

extension AppBlacklistTests {
    @Test(.timeLimit(.minutes(1))) func manualStartWithOnlyAnExcludedAppOnTheMicRecordsUntilStopped() async throws {
        let memos = TriggeringApp(bundleID: "com.apple.VoiceMemos", name: "Voice Memos")
        AppBlacklist().add(bundleID: memos.bundleID, name: memos.name)
        let (app, monitor, _) = try await startManualRecording(micApps: [memos])
        #expect(snapshot(app).isRecordingUntilStopped)

        monitor.simulateDeactivation()
        #expect(app.state == .recording)
    }
}

@Test(.timeLimit(.minutes(1))) func recordingUntilStoppedSurvivesAMicRestart() async throws {
    let (app, monitor, _) = try await startManualRecording(micApps: [])

    monitor.simulateDeactivation()
    #expect(app.state == .recording)
    monitor.simulateActivation()
    #expect(app.state == .recording)
}

@Test(.timeLimit(.minutes(1))) func endedCallIsShownUntilTheRecordingStops() async throws {
    let (app, monitor, _) = try await startManualRecording(micApps: [])
    let call = EndedCall(appName: "Zoom", endedAt: Date())

    monitor.delegate?.micMonitorDidChangeEndedCall(call)
    #expect(snapshot(app).endedCall == call)

    app.stopRecording()
    try await awaitState(app, .idle)
    #expect(snapshot(app).endedCall == nil)
}

@Test(.timeLimit(.minutes(1))) func endedCallReportedAfterTheRecordingIsIgnored() async throws {
    let (app, monitor, _) = try await startManualRecording(micApps: [])
    app.stopRecording()
    try await awaitState(app, .idle)

    monitor.delegate?.micMonitorDidChangeEndedCall(EndedCall(appName: "Zoom", endedAt: Date()))
    #expect(snapshot(app).endedCall == nil)
}

// MARK: - Last auto-record decision

@Test(.timeLimit(.minutes(1))) func excludedAppOnTheMicRecordsTheDecision() async throws {
    let monitor = MockMicMonitor()
    let app = App(config: makeConfig(), micMonitor: monitor, factory: MockRecordingFactory())
    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)

    app.skipExcludedApp(TriggeringApp(bundleID: "com.apple.VoiceMemos", name: "Voice Memos"))
    try await awaitState(app, .idle)
    #expect(app.lastDecision?.text == "mic held by Voice Memos, excluded app")
}

@Test(.timeLimit(.minutes(1))) func consentTimeoutRecordsTheDecision() async throws {
    let monitor = MockMicMonitor()
    let app = App(config: makeConfig(consentTimeoutSeconds: 0.1), micMonitor: monitor, factory: MockRecordingFactory())
    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)
    try await awaitState(app, .idle)
    #expect(app.lastDecision?.text == "call not recorded, no answer within 0 s")
}

@Test(.timeLimit(.minutes(1))) func graceCancelRecordsTheDecisionAndTheNextRecordingClearsIt() async throws {
    let monitor = MockMicMonitor()
    let app = App(config: makeConfig(gracePeriodSeconds: 1.0), micMonitor: monitor, factory: MockRecordingFactory())
    app.externalAppsUsingMic = { [TriggeringApp(bundleID: "us.zoom.xos", name: "zoom.us")] }
    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)
    app.approveRecording()
    try await awaitState(app, .recording)
    monitor.simulateDeactivation()
    try await awaitState(app, .stopping)
    monitor.simulateActivation()
    try await awaitState(app, .recording)
    #expect(app.lastDecision?.text == "mic came back at call end, recording continues")

    app.stopRecording()
    try await awaitState(app, .idle)
    app.manualStartRecording()
    try await awaitState(app, .recording)
    #expect(app.lastDecision == nil)
}

@Test(.timeLimit(.minutes(1))) func graceActivityWithoutACallAppRecordsTheDecision() async throws {
    let monitor = MockMicMonitor()
    let app = App(config: makeConfig(gracePeriodSeconds: 1.0), micMonitor: monitor, factory: MockRecordingFactory())
    app.externalAppsUsingMic = { [] }
    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)
    app.approveRecording()
    try await awaitState(app, .recording)
    monitor.simulateDeactivation()
    try await awaitState(app, .stopping)
    monitor.simulateActivation()
    try await awaitState(app, .stopping)
    #expect(app.lastDecision?.text == "mic activity at call end ignored, no call app on the mic")
}

@Test(.timeLimit(.minutes(1))) func declinedConsentAndHeldRecordingRecordTheirDecisions() async throws {
    let monitor = MockMicMonitor()
    let app = App(config: makeConfig(), micMonitor: monitor, factory: MockRecordingFactory())
    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)
    app.cancelPendingConsent()
    try await awaitState(app, .idle)
    #expect(app.lastDecision?.text == "call not recorded, Ignore chosen")

    app.manualStartRecording()
    try await awaitState(app, .recording)
    app.micMonitorDidHoldRecording(playingApps: ["Google Chrome"])
    let deadline = Date().addingTimeInterval(2)
    while app.lastDecision == nil, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
    #expect(app.lastDecision?.text == "recording held, Google Chrome still playing audio")
}

@Test func decisionMenuTitleShowsTheTime() throws {
    let utc = try #require(TimeZone(identifier: "UTC"))
    let decision = AutoRecordDecision(text: "mic held by Voice Memos, excluded app", date: Date(timeIntervalSince1970: 14 * 3600 + 2 * 60))
    #expect(decision.menuTitle(timeZone: utc) == "Last: 14:02 — mic held by Voice Memos, excluded app")
}

// MARK: - Far-end silence wiring

@Test(.timeLimit(.minutes(1))) func farEndSilenceCheckRunsOnlyWhenACallAppIsOnTheMic() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let app = App(config: makeConfig(), micMonitor: monitor, factory: factory)
    try app.start()

    app.externalAppsUsingMic = { [] }
    app.manualStartRecording()
    try await awaitState(app, .recording)
    #expect(factory.lastSession?.onFarEndSilence == nil)
    app.stopRecording()
    try await awaitState(app, .idle)

    app.externalAppsUsingMic = { [TriggeringApp(bundleID: "us.zoom.xos", name: "zoom.us")] }
    app.manualStartRecording()
    try await awaitState(app, .recording)
    #expect(factory.lastSession?.onFarEndSilence != nil)
}

@Test(.timeLimit(.minutes(1))) func recordingStaysInProgressUntilItsFilesAreSaved() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let app = App(config: makeConfig(), micMonitor: monitor, factory: factory)

    try app.start()
    monitor.simulateActivation()
    try await awaitState(app, .pendingConsent)
    app.approveRecording()
    try await awaitState(app, .recording)
    #expect(app.isRecordingInProgress)

    let session = try #require(factory.lastSession)
    session.holdsMerge = true
    app.stopRecording()
    try await awaitState(app, .idle)
    #expect(app.isRecordingInProgress)

    session.heldMerge?(nil)
    let deadline = Date().addingTimeInterval(2)
    while app.isRecordingInProgress, Date() < deadline {
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(!app.isRecordingInProgress)
}
