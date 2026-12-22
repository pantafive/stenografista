import Foundation
@testable import Stenografista
import Testing

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let day: TimeInterval = 86_400

@Test func verdictFromTheTapBuffers() {
    #expect(SystemAudioTest.verdict(tapStarted: false, anySound: false, tonePeak: 0) == .refused)
    #expect(SystemAudioTest.verdict(tapStarted: true, anySound: false, tonePeak: 0) == .silent)
    #expect(SystemAudioTest.verdict(tapStarted: true, anySound: true, tonePeak: 30) == .silent)
    #expect(SystemAudioTest.verdict(tapStarted: true, anySound: true, tonePeak: 3000) == .heard)
}

@Test func testIsSuggestedWhenNeverRunStaleClearedOrFailed() {
    #expect(SystemAudioTest.shouldSuggest(nil, now: now))
    let recent = SystemAudioTestRecord(verdict: .heard, testedAt: now - 3 * day)
    #expect(SystemAudioTest.shouldSuggest(recent, now: now) == false)
    #expect(SystemAudioTest.shouldSuggest(.init(verdict: .heard, testedAt: now - 31 * day), now: now))
    #expect(SystemAudioTest.shouldSuggest(.init(verdict: .cleared, testedAt: now), now: now))
    #expect(SystemAudioTest.shouldSuggest(.init(verdict: .silent, testedAt: now), now: now))
    #expect(SystemAudioTest.shouldSuggest(.init(verdict: .refused, testedAt: now), now: now))
}

@Test func statusTextNamesTheAgeAndThePermission() {
    #expect(SystemAudioTest.statusText(nil, now: now) == "System audio: never tested")
    #expect(SystemAudioTest.statusText(.init(verdict: .heard, testedAt: now - 3 * day), now: now)
        == "System audio: heard 3 days ago")
    #expect(SystemAudioTest.statusText(.init(verdict: .heard, testedAt: now - 3600), now: now)
        == "System audio: heard today")
    #expect(SystemAudioTest.statusText(.init(verdict: .heard, testedAt: now - 40 * day), now: now)
        == "System audio: heard 40 days ago, test again")
    #expect(SystemAudioTest.statusText(.init(verdict: .silent, testedAt: now), now: now)
        .contains("Screen & System Audio Recording"))
    #expect(SystemAudioTest.statusText(.init(verdict: .refused, testedAt: now), now: now)
        .contains("Screen & System Audio Recording"))
}

@Test func recordRoundTripsThroughUserDefaults() throws {
    let suite = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
    let store = try #require(UserDefaults(suiteName: suite))
    defer { try? FileManager.default.removeItem(atPath: suite + ".plist") }
    #expect(ConfigStore.loadSystemAudioTest(from: store) == nil)
    let record = SystemAudioTestRecord(verdict: .heard, testedAt: now)
    ConfigStore.saveSystemAudioTest(record, to: store)
    #expect(ConfigStore.loadSystemAudioTest(from: store) == record)
}

@Test func theAutomaticRunKeepsOnlyAPass() {
    #expect(SystemAudioTest.keeps(.heard, automatic: true))
    #expect(SystemAudioTest.keeps(.silent, automatic: true) == false)
    #expect(SystemAudioTest.keeps(.refused, automatic: true) == false)
    #expect(SystemAudioTest.keeps(.silent, automatic: false))
    #expect(SystemAudioTest.keeps(.refused, automatic: false))
}

@Test func theAutomaticRunIsAttemptedOncePerInstall() throws {
    let suite = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
    let store = try #require(UserDefaults(suiteName: suite))
    defer { try? FileManager.default.removeItem(atPath: suite + ".plist") }
    #expect(ConfigStore.systemAudioAutoTestAttempted(in: store) == false)
    ConfigStore.markSystemAudioAutoTestAttempted(in: store)
    #expect(ConfigStore.systemAudioAutoTestAttempted(in: store))
}
