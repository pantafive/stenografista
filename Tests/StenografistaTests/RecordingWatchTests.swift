import Foundation
@testable import Stenografista
import Testing

@Suite("Recording watch")
struct RecordingWatchTests {
    private var watch = RecordingWatch(startedAt: 0, patience: 15)

    @Test mutating func bug_callAudioThatNeverArrivesIsAProblem() {
        watch.saved(.microphone, at: 15)

        #expect(watch.problems(at: 15, expectsCallAudio: true) == [.callAudioMissing])
    }

    @Test mutating func bug_aMicrophoneThatNeverArrivesIsAProblem() {
        watch.saved(.system, at: 15)

        #expect(watch.problems(at: 15, expectsCallAudio: true) == [.microphoneMissing])
    }

    @Test mutating func bug_audioThatCannotBeWrittenIsAProblem() {
        watch.failedToSave(.microphone)
        watch.failedToSave(.system)

        #expect(watch.problems(at: 15, expectsCallAudio: true) == [.recordingNotSaved])
    }

    @Test mutating func aShortGapIsNotAProblem() {
        watch.failedToSave(.microphone)

        #expect(watch.problems(at: 14, expectsCallAudio: true).isEmpty)
    }

    @Test mutating func theProblemEndsWhenAudioIsSavedAgain() {
        watch.failedToSave(.microphone)
        _ = watch.problems(at: 15, expectsCallAudio: true)

        watch.saved(.microphone, at: 16)
        watch.saved(.system, at: 16)

        #expect(watch.problems(at: 18, expectsCallAudio: true).isEmpty)
    }

    @Test mutating func bug_aPauseInTheCallDoesNotEndTheProblem() {
        watch.saved(.microphone, at: 15)
        _ = watch.problems(at: 15, expectsCallAudio: true)

        #expect(watch.problems(at: 18, expectsCallAudio: false) == [.callAudioMissing])
    }

    @Test mutating func patienceStartsWhenTheCallStartsToPlay() {
        for now in stride(from: 3.0, through: 60, by: 3) {
            watch.saved(.microphone, at: now)
            #expect(watch.problems(at: now, expectsCallAudio: false).isEmpty)
        }
        watch.saved(.microphone, at: 74)

        #expect(watch.problems(at: 74, expectsCallAudio: true).isEmpty)
        #expect(watch.problems(at: 75, expectsCallAudio: true) == [.callAudioMissing])
    }
}
