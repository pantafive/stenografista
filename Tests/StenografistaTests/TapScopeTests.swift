import Foundation
@testable import Stenografista
import Testing

private func process(_ object: UInt32, _ bundleID: String, playing: Bool = false) -> AudioProcessEntry {
    AudioProcessEntry(object: object, bundleID: bundleID, playing: playing)
}

private let chromeCall = [
    process(10, "com.google.Chrome"),
    process(11, "com.google.Chrome.helper", playing: true),
    process(12, "com.google.Chrome.helper.Renderer"),
    process(20, "com.spotify.client", playing: true),
    process(30, "com.google.ChromeCanary", playing: true)
]

// MARK: - Family prefix

@Test func familyStripsTheHelperSuffix() {
    #expect(TapScope.family(of: "com.google.Chrome.helper") == "com.google.Chrome")
    #expect(TapScope.family(of: "com.google.Chrome.helper.Renderer") == "com.google.Chrome")
    #expect(TapScope.family(of: "com.microsoft.edgemac.Helper") == "com.microsoft.edgemac")
    #expect(TapScope.family(of: "us.zoom.xos") == "us.zoom.xos")
}

@Test func familyMatchingIsDotBounded() {
    #expect(TapScope.matches("com.google.Chrome.helper", family: "com.google.Chrome"))
    #expect(TapScope.matches("com.google.Chrome", family: "com.google.Chrome"))
    #expect(!TapScope.matches("com.google.ChromeCanary", family: "com.google.Chrome"))
    #expect(!TapScope.matches("com.spotify.client", family: "com.google.Chrome"))
    #expect(!TapScope.matches("anything", family: ""))
}

@Test func familiesDropExcludedApps() {
    let families = TapScope.families(
        of: ["com.google.Chrome.helper", "us.zoom.xos", "com.apple.VoiceMemos"],
        excluding: ["com.apple.VoiceMemos"]
    )
    #expect(families == ["com.google.Chrome", "us.zoom.xos"])
}

// MARK: - Scope selection

@Test func aKnownCallAppScopesTheTapToItsFamily() {
    #expect(TapScope.initial(families: ["com.google.Chrome"], processes: chromeCall) == .apps([10, 11, 12]))
}

@Test func noFamilyOrNothingRunningFallsBackToGlobal() {
    #expect(TapScope.initial(families: [], processes: chromeCall) == .global)
    #expect(TapScope.initial(families: ["us.zoom.xos"], processes: chromeCall) == .global)
}

// MARK: - Rewrite on the poll

@Test func rewriteOnlyWhenTheProcessSetChanges() {
    let current = TapScope.apps([10, 11, 12])
    #expect(TapScope.next(current: current, families: ["com.google.Chrome"], processes: chromeCall, fellBack: false) == nil)
    #expect(TapScope.next(current: .apps([12, 11, 10]), families: ["com.google.Chrome"], processes: chromeCall, fellBack: false) == nil)

    let zoomJoined = chromeCall + [process(40, "us.zoom.xos", playing: true)]
    #expect(TapScope.next(current: current, families: ["com.google.Chrome", "us.zoom.xos"], processes: zoomJoined, fellBack: false)
        == .apps([10, 11, 12, 40]))
}

@Test func aGlobalStartBecomesScopedOnceTheAppIsRunning() {
    #expect(TapScope.next(current: .global, families: ["com.google.Chrome"], processes: chromeCall, fellBack: false)
        == .apps([10, 11, 12]))
}

@Test func noRewriteWhenTheAppQuitAfterAFallbackOrWithoutAFamily() {
    let current = TapScope.apps([10, 11, 12])
    let quit = [process(20, "com.spotify.client", playing: true)]
    #expect(TapScope.next(current: current, families: ["com.google.Chrome"], processes: quit, fellBack: false) == nil)
    #expect(TapScope.next(current: .global, families: ["com.google.Chrome"], processes: chromeCall, fellBack: true) == nil)
    #expect(TapScope.next(current: .global, families: [], processes: chromeCall, fellBack: false) == nil)
}

// MARK: - Proof and fallback

@Test func aScopedTapThatNeverDeliversSoundFallsBackAfterTheWindow() {
    let applied = Date()
    let scoped = TapScope.apps([11])
    #expect(!TapScope.shouldFallBack(current: scoped, appliedAt: applied, lastSound: nil, now: applied + 29))
    #expect(TapScope.shouldFallBack(current: scoped, appliedAt: applied, lastSound: nil, now: applied + 30))
    #expect(TapScope.shouldFallBack(current: scoped, appliedAt: applied, lastSound: applied - 1, now: applied + 31))
    #expect(!TapScope.shouldFallBack(current: scoped, appliedAt: applied, lastSound: applied + 2, now: applied + 60))
    #expect(!TapScope.shouldFallBack(current: .global, appliedAt: applied, lastSound: nil, now: applied + 60))
}

// MARK: - Watchdog

@Test func watchdogAsksOnlyAboutTheScopedApps() {
    let silentCall = [process(11, "com.google.Chrome.helper"), process(20, "com.spotify.client", playing: true)]
    #expect(!TapScope.expectsAudio(families: ["com.google.Chrome"], scoped: true, processes: silentCall))
    #expect(TapScope.expectsAudio(families: ["com.google.Chrome"], scoped: false, processes: silentCall))
    #expect(TapScope.expectsAudio(families: ["com.google.Chrome"], scoped: true, processes: chromeCall))
}

// MARK: - App wiring

@Test(.timeLimit(.minutes(1))) func theTriggeringAppScopesTheTapAndPollsAreForwarded() async throws {
    let monitor = MockMicMonitor()
    let factory = MockRecordingFactory()
    let app = App(
        config: Config(transcriptionEnabled: false, summaryEnabled: false, consentTimeoutSeconds: 60),
        micMonitor: monitor, factory: factory
    )
    app.externalAppsUsingMic = { [] }
    try app.start()
    monitor.simulateActivation()
    let deadline = Date().addingTimeInterval(2)
    while app.state != .pendingConsent, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
    app.approveRecording(triggeringApp: TriggeringApp(bundleID: "com.google.Chrome.helper", name: "Google Chrome"))
    while app.state != .recording, Date() < deadline + 2 { try await Task.sleep(nanoseconds: 10_000_000) }

    let capture = try #require(factory.lastCapture)
    #expect(capture.callAppFamilies == ["com.google.Chrome"])
    app.micMonitorDidPoll(callApps: ["us.zoom.xos"])
    while capture.followedCallApps.isEmpty, Date() < deadline + 4 { try await Task.sleep(nanoseconds: 10_000_000) }
    #expect(capture.followedCallApps == [["us.zoom.xos"]])
}
