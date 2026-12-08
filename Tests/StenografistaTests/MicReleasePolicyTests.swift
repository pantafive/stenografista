@testable import Stenografista
import Testing

@Test func micReleaseHoldsWhileCallAppPlays() {
    #expect(MicReleasePolicy.shouldHold(
        callApps: ["org.mozilla.firefox"], playingApps: ["org.mozilla.firefox", "com.spotify.client"],
        releasedFor: 60, silentFor: 2))
}

@Test func micReleaseStopsWhenOnlyOtherAppsPlay() {
    #expect(!MicReleasePolicy.shouldHold(
        callApps: ["us.zoom.xos"], playingApps: ["com.spotify.client"], releasedFor: 0, silentFor: 0))
}

@Test func micReleaseStopsWithNoKnownCallApp() {
    #expect(!MicReleasePolicy.shouldHold(
        callApps: [], playingApps: ["org.mozilla.firefox"], releasedFor: 0, silentFor: 0))
}

@Test func micReleaseHoldIsBounded() {
    #expect(!MicReleasePolicy.shouldHold(
        callApps: ["org.mozilla.firefox"], playingApps: ["org.mozilla.firefox"],
        releasedFor: MicReleasePolicy.maxHoldSeconds, silentFor: 0))
}

@Test func micReleaseStopsWhenCallAppPlaysOnlySilence() {
    let chrome: Set = ["com.google.Chrome.helper"]
    #expect(MicReleasePolicy.shouldHold(
        callApps: chrome, playingApps: chrome, releasedFor: 30, silentFor: MicReleasePolicy.maxSilenceSeconds - 1))
    #expect(!MicReleasePolicy.shouldHold(
        callApps: chrome, playingApps: chrome, releasedFor: 30, silentFor: MicReleasePolicy.maxSilenceSeconds))
    #expect(!MicReleasePolicy.shouldHold(callApps: chrome, playingApps: chrome, releasedFor: 0, silentFor: .infinity))
}
