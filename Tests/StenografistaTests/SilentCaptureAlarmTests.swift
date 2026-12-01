import Foundation
@testable import Stenografista
import Testing

@Test func silentCaptureAlarmFiresAfterGraceWithNoAudio() {
    #expect(SilentCaptureAlarm.shouldAlert(
        elapsed: SilentCaptureAlarm.graceSeconds, micHeard: false, systemHeard: false, alreadyAlerted: false))
}

@Test func silentCaptureAlarmWaitsOutTheGraceWindow() {
    #expect(!SilentCaptureAlarm.shouldAlert(
        elapsed: SilentCaptureAlarm.graceSeconds - 1, micHeard: false, systemHeard: false, alreadyAlerted: false))
}

@Test func silentCaptureAlarmIgnoresAMutedHostWhenTheCallIsAudible() {
    #expect(!SilentCaptureAlarm.shouldAlert(
        elapsed: 600, micHeard: false, systemHeard: true, alreadyAlerted: false))
}

@Test func silentCaptureAlarmIgnoresASilentCallWhenTheMicWorks() {
    #expect(!SilentCaptureAlarm.shouldAlert(
        elapsed: 600, micHeard: true, systemHeard: false, alreadyAlerted: false))
}

@Test func silentCaptureAlarmFiresOnlyOnce() {
    #expect(!SilentCaptureAlarm.shouldAlert(
        elapsed: 600, micHeard: false, systemHeard: false, alreadyAlerted: true))
}
