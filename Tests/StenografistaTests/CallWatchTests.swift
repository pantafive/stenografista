import Foundation
@testable import Stenografista
import Testing

private let zoom = TriggeringApp(bundleID: "us.zoom.xos", name: "Zoom")
private let slack = TriggeringApp(bundleID: "com.tinyspeck.slackmacgap.helper", name: "Slack")
private let dictation = TriggeringApp(bundleID: "com.pais.handy", name: "Handy")
private let start = Date(timeIntervalSince1970: 1_774_087_200)

private func after(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

private extension CallWatch {
    mutating func observe(
        _ micApps: [TriggeringApp], playing: [TriggeringApp] = [], heardAt: TimeInterval? = nil, at seconds: TimeInterval
    ) {
        observe(
            micApps: micApps, playingApps: Set(playing.map(\.bundleID)),
            callAudioHeardAt: after(heardAt ?? seconds), now: after(seconds)
        )
    }
}

@Suite("CallWatch")
struct CallWatchTests {
    @Test func callEndsWhenItsAppReleasesTheMic() {
        var watch = CallWatch()
        watch.observe([zoom], at: 0)
        #expect(watch.endedCall == nil)
        watch.observe([], at: 5)
        #expect(watch.endedCall == EndedCall(appName: "Zoom", endedAt: after(5)))
        watch.observe([], at: 10)
        #expect(watch.endedCall == EndedCall(appName: "Zoom", endedAt: after(5)))
    }

    @Test func recordingWithoutACallHasNoEndedCall() {
        var watch = CallWatch()
        watch.observe([], at: 0)
        watch.observe([], at: 5)
        #expect(watch.endedCall == nil)
    }

    @Test func mutedCallThatStillPlaysHasNotEnded() {
        var watch = CallWatch()
        watch.observe([zoom], at: 0)
        watch.observe([], playing: [zoom], at: 5)
        #expect(watch.endedCall == nil)
    }

    @Test func endOfASilentCallCountsFromTheMicRelease() {
        var watch = CallWatch()
        watch.observe([zoom], at: 0)
        watch.observe([], playing: [zoom], at: 5)
        watch.observe([], playing: [zoom], heardAt: 5, at: 65)
        #expect(watch.endedCall == EndedCall(appName: "Zoom", endedAt: after(5)))
    }

    @Test func callThatTakesTheMicBackEndsWithItsLastRelease() {
        var watch = CallWatch()
        watch.observe([zoom], at: 0)
        watch.observe([], playing: [zoom], at: 5)
        watch.observe([zoom], at: 10)
        watch.observe([], at: 15)
        #expect(watch.endedCall == EndedCall(appName: "Zoom", endedAt: after(15)))
    }

    @Test func nextCallClearsTheEndedOne() {
        var watch = CallWatch()
        watch.observe([zoom], at: 0)
        watch.observe([], at: 5)
        watch.observe([zoom], at: 10)
        #expect(watch.endedCall == nil)
        watch.observe([], at: 15)
        #expect(watch.endedCall == EndedCall(appName: "Zoom", endedAt: after(15)))
    }

    @Test func dictationAtTheEndOfACallDoesNotGiveTheName() {
        var watch = CallWatch()
        watch.observe([zoom], at: 0)
        watch.observe([dictation, zoom], at: 5)
        watch.observe([], at: 10)
        #expect(watch.endedCall?.appName == "Zoom")
    }

    @Test func nextCallInAnotherAppGivesTheName() {
        var watch = CallWatch()
        watch.observe([zoom], at: 0)
        watch.observe([slack], at: 5)
        watch.observe([], at: 10)
        #expect(watch.endedCall == EndedCall(appName: "Slack", endedAt: after(10)))
    }

    @Test func dictationAtTheStartOfACallDoesNotGiveTheName() {
        var watch = CallWatch()
        watch.observe([dictation], at: 0)
        watch.observe([dictation, zoom], at: 5)
        watch.observe([zoom], at: 10)
        watch.observe([], at: 15)
        #expect(watch.endedCall?.appName == "Zoom")
    }

    @Test func dictationDuringAMutedCallDoesNotEndIt() {
        var watch = CallWatch()
        watch.observe([zoom], at: 0)
        watch.observe([dictation], playing: [zoom], at: 5)
        watch.observe([], playing: [zoom], at: 10)
        #expect(watch.endedCall == nil)
    }

    @Test func earlierCallAppThatKeepsPlayingDoesNotDelayTheNextEnd() {
        var watch = CallWatch()
        watch.observe([zoom], at: 0)
        watch.observe([slack], playing: [zoom, slack], at: 5)
        watch.observe([slack], playing: [zoom, slack], at: 5 + MicReleasePolicy.maxHoldSeconds)
        watch.observe([], playing: [zoom], at: 1805)
        #expect(watch.endedCall == EndedCall(appName: "Slack", endedAt: after(1805)))
    }

    @Test func ofTwoCallsThatEndTogetherTheLaterReleaseGivesTheName() {
        var watch = CallWatch()
        watch.observe([zoom], at: 0)
        watch.observe([slack], playing: [zoom, slack], at: 5)
        watch.observe([], playing: [zoom, slack], at: 10)
        watch.observe([], at: 15)
        #expect(watch.endedCall == EndedCall(appName: "Slack", endedAt: after(10)))
    }

    @Test func excludedAppIsNotACall() {
        var watch = CallWatch(excludedApps: [dictation.bundleID])
        watch.observe([dictation], at: 0)
        watch.observe([], at: 5)
        #expect(watch.endedCall == nil)
    }
}

@Suite("Ended call in the menu")
struct EndedCallTitleTests {
    private let call = EndedCall(appName: "Zoom", endedAt: start)

    @Test func titleShowsTheAppAndTheTimeSinceTheEnd() {
        #expect(call.menuTitle(now: after(180)) == "Zoom call ended 3 min ago — still\u{00A0}recording")
        #expect(call.menuTitle(now: after(4800)) == "Zoom call ended 1 h 20 min ago — still\u{00A0}recording")
    }

    @Test func titleOfACallThatHasJustEnded() {
        #expect(call.menuTitle(now: after(59)) == "Zoom call ended just now — still\u{00A0}recording")
    }

    @Test func rowBreaksAfterTheDash() {
        let row = StatusMenuHeader.note(call.menuTitle(now: after(180)))
        #expect(row.string == "Zoom call ended 3 min ago —\nstill\u{00A0}recording")
    }
}
