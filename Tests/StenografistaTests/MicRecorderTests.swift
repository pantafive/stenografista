@testable import Stenografista
import Testing

@Test func bug_microphoneWithoutPermissionDoesNotStart() {
    let recorder = MicRecorder(config: Config(), isAllowed: { false })

    #expect(throws: MicRecorderError.notAllowed) { try recorder.start() }
}
