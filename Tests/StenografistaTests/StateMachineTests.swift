import Foundation
@testable import Stenografista
import Testing

// MARK: - Helpers

private typealias SMA = StateMachine.Action

private func makeContext(
    isMonitoring: Bool = true,
    suppressRecording: Bool = false,
    recordingConfirmed: Bool = true,
    isRecordingUntilStopped: Bool = false,
    consentTimeoutSeconds: TimeInterval = 30,
    gracePeriodSeconds: TimeInterval = 5
) -> StateMachine.Context {
    StateMachine.Context(
        isMonitoring: isMonitoring,
        suppressRecording: suppressRecording,
        recordingConfirmed: recordingConfirmed,
        isRecordingUntilStopped: isRecordingUntilStopped,
        consentTimeoutSeconds: consentTimeoutSeconds,
        gracePeriodSeconds: gracePeriodSeconds
    )
}

// MARK: - idle transitions

@Test func smIdleMicActivatedWithoutSuppression() {
    let ctx = makeContext(suppressRecording: false, consentTimeoutSeconds: 30)
    let (state, actions) = StateMachine.transition(from: .idle, on: .micActivated, context: ctx)
    #expect(state == .pendingConsent)
    #expect(actions.contains(SMA.setMicActive(true)))
    #expect(actions.contains(SMA.notifyStateChange))
    #expect(actions.contains(SMA.startConsentTimer(30)))
}

@Test func smIdleMicActivatedWithSuppression() {
    let ctx = makeContext(suppressRecording: true)
    let (state, actions) = StateMachine.transition(from: .idle, on: .micActivated, context: ctx)
    #expect(state == .idle)
    #expect(actions == [SMA.setMicActive(true)])
}

@Test func smIdleMicDeactivated() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .idle, on: .micDeactivated, context: ctx)
    #expect(state == .idle)
    #expect(actions.contains(SMA.setMicActive(false)))
    #expect(actions.contains(SMA.clearSuppression))
    #expect(actions.contains(SMA.notifyStateChange))
}

@Test func smIdleManualStartWithMonitoring() {
    let ctx = makeContext(isMonitoring: true)
    let (state, actions) = StateMachine.transition(from: .idle, on: .manualStart, context: ctx)
    #expect(state == .recording)
    #expect(actions.contains(SMA.clearSuppression))
    #expect(actions.contains(SMA.clearTriggeringApp))
    #expect(actions.contains(SMA.startManualRecording))
    #expect(actions.contains(SMA.markConfirmed))
    #expect(actions.contains(SMA.notifyStateChange))
}

@Test func smIdleManualStartWithoutMonitoring() {
    let ctx = makeContext(isMonitoring: false)
    let (state, actions) = StateMachine.transition(from: .idle, on: .manualStart, context: ctx)
    #expect(state == .idle)
    #expect(actions.isEmpty)
}

// MARK: - pendingConsent transitions

@Test func smPendingConsentMicActivated() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .pendingConsent, on: .micActivated, context: ctx)
    #expect(state == .pendingConsent)
    #expect(actions == [SMA.setMicActive(true)])
}

@Test func smPendingConsentMicDeactivated() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .pendingConsent, on: .micDeactivated, context: ctx)
    #expect(state == .idle)
    #expect(actions.contains(SMA.setMicActive(false)))
    #expect(actions.contains(SMA.clearSuppression))
    #expect(actions.contains(SMA.cancelConsentTimer))
    #expect(actions.contains(SMA.notifyStateChange))
}

@Test func smPendingConsentUserApprovedWithApp() {
    let app = TriggeringApp(bundleID: "com.test.app", name: "TestApp")
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .pendingConsent, on: .userApproved(app), context: ctx)
    #expect(state == .recording)
    #expect(actions.contains(SMA.cancelConsentTimer))
    #expect(actions.contains(SMA.setTriggeringApp(app)))
    #expect(actions.contains(SMA.startRecording(app)))
    #expect(actions.contains(SMA.notifyStateChange))
}

@Test func smPendingConsentUserApprovedWithoutApp() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .pendingConsent, on: .userApproved(nil), context: ctx)
    #expect(state == .recording)
    #expect(actions.contains(SMA.cancelConsentTimer))
    #expect(actions.contains(SMA.setTriggeringApp(nil)))
    #expect(actions.contains(SMA.startRecording(nil)))
    #expect(actions.contains(SMA.notifyStateChange))
}

@Test func smPendingConsentUserDeclined() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .pendingConsent, on: .userDeclined, context: ctx)
    #expect(state == .idle)
    #expect(actions.contains(SMA.cancelConsentTimer))
    #expect(actions.contains(SMA.suppress))
    #expect(actions.contains(SMA.notifyStateChange))
}

@Test func smPendingConsentConsentTimeout() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .pendingConsent, on: .consentTimeout, context: ctx)
    #expect(state == .idle)
    #expect(actions.contains(SMA.suppress))
    #expect(actions.contains(SMA.notifyStateChange))
}

@Test func smPendingConsentManualStart() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .pendingConsent, on: .manualStart, context: ctx)
    #expect(state == .recording)
    #expect(actions.contains(SMA.cancelConsentTimer))
    #expect(actions.contains(SMA.clearSuppression))
    #expect(actions.contains(SMA.clearTriggeringApp))
    #expect(actions.contains(SMA.startManualRecording))
    #expect(actions.contains(SMA.markConfirmed))
    #expect(actions.contains(SMA.notifyStateChange))
}

@Test func smPendingConsentManualStop() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .pendingConsent, on: .manualStop, context: ctx)
    #expect(state == .idle)
    #expect(actions.contains(SMA.cancelConsentTimer))
    #expect(actions.contains(SMA.notifyStateChange))
}

// MARK: - recording transitions

@Test func smRecordingMicActivated() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .recording, on: .micActivated, context: ctx)
    #expect(state == .recording)
    #expect(actions == [SMA.setMicActive(true)])
}

@Test func smRecordingMicDeactivated() {
    let ctx = makeContext(gracePeriodSeconds: 5)
    let (state, actions) = StateMachine.transition(from: .recording, on: .micDeactivated, context: ctx)
    #expect(state == .stopping)
    #expect(actions.contains(SMA.setMicActive(false)))
    #expect(actions.contains(SMA.clearSuppression))
    #expect(actions.contains(SMA.startGracePeriod(5)))
    #expect(actions.contains(SMA.notifyStateChange))
}

@Test func smRecordingUntilStoppedOutlivesTheMic() {
    let ctx = makeContext(isRecordingUntilStopped: true)
    let (state, actions) = StateMachine.transition(from: .recording, on: .micDeactivated, context: ctx)
    #expect(state == .recording)
    #expect(actions == [SMA.setMicActive(false)])
}

@Test func smRecordingManualStop() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .recording, on: .manualStop, context: ctx)
    #expect(state == .idle)
    #expect(actions.contains(SMA.cancelGracePeriod))
    #expect(actions.contains(SMA.stopRecording))
    #expect(actions.contains(SMA.notifyStateChange))
}

@Test func smRecordingConfirmRecording() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .recording, on: .confirmRecording, context: ctx)
    #expect(state == .recording)
    #expect(actions.contains(SMA.cancelConfirmationTimer))
    #expect(actions.contains(SMA.markConfirmed))
    #expect(actions.contains(SMA.clearSuppression))
}

@Test func smRecordingDiscardRecording() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .recording, on: .discardRecording, context: ctx)
    #expect(state == .idle)
    #expect(actions.contains(SMA.discardRecording))
    #expect(actions.contains(SMA.suppress))
    #expect(actions.contains(SMA.notifyStateChange))
}

// MARK: - stopping transitions

@Test func smStoppingMicActivated() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .stopping, on: .micActivated, context: ctx)
    #expect(state == .recording)
    #expect(actions.contains(SMA.setMicActive(true)))
    #expect(actions.contains(SMA.cancelGracePeriod))
    #expect(actions.contains(SMA.notifyStateChange))
}

@Test func smStoppingMicDeactivated() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .stopping, on: .micDeactivated, context: ctx)
    #expect(state == .stopping)
    #expect(actions.contains(SMA.setMicActive(false)))
    #expect(actions.contains(SMA.clearSuppression))
    #expect(actions.contains(SMA.notifyStateChange))
}

@Test func smStoppingGracePeriodExpiredWhenConfirmed() {
    let ctx = makeContext(recordingConfirmed: true)
    let (state, actions) = StateMachine.transition(from: .stopping, on: .gracePeriodExpired, context: ctx)
    #expect(state == .idle)
    #expect(actions == [SMA.stopRecording, SMA.notifyStateChange])
}

@Test func smStoppingGracePeriodExpiredWhenNotConfirmed() {
    let ctx = makeContext(recordingConfirmed: false)
    let (state, actions) = StateMachine.transition(from: .stopping, on: .gracePeriodExpired, context: ctx)
    #expect(state == .idle)
    #expect(actions == [SMA.discardRecording, SMA.suppress, SMA.notifyStateChange])
}

@Test func smStoppingManualStop() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .stopping, on: .manualStop, context: ctx)
    #expect(state == .idle)
    #expect(actions.contains(SMA.cancelGracePeriod))
    #expect(actions.contains(SMA.stopRecording))
    #expect(actions.contains(SMA.notifyStateChange))
}

@Test func smStoppingConfirmRecording() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .stopping, on: .confirmRecording, context: ctx)
    #expect(state == .stopping)
    #expect(actions.contains(SMA.cancelConfirmationTimer))
    #expect(actions.contains(SMA.markConfirmed))
    #expect(actions.contains(SMA.clearSuppression))
}

@Test func smStoppingDiscardRecording() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .stopping, on: .discardRecording, context: ctx)
    #expect(state == .idle)
    #expect(actions.contains(SMA.cancelGracePeriod))
    #expect(actions.contains(SMA.discardRecording))
    #expect(actions.contains(SMA.suppress))
    #expect(actions.contains(SMA.notifyStateChange))
}

// MARK: - Default (unhandled events)

@Test func smUnhandledEventIsNoOp() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .idle, on: .gracePeriodExpired, context: ctx)
    #expect(state == .idle)
    #expect(actions.isEmpty)
}

@Test func smConsentTimeoutWhileRecordingIsNoOp() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .recording, on: .consentTimeout, context: ctx)
    #expect(state == .recording)
    #expect(actions.isEmpty)
}

// MARK: - recordingStartFailed

@Test func smRecordingStartFailedReturnsToIdle() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .recording, on: .recordingStartFailed, context: ctx)
    #expect(state == .idle)
    #expect(actions.contains(SMA.notifyStateChange))
}

// MARK: - blacklistAndDiscard

@Test func smBlacklistAndDiscardFromPendingConsent() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .pendingConsent, on: .blacklistAndDiscard, context: ctx)
    #expect(state == .idle)
    #expect(actions.contains(SMA.cancelConsentTimer))
    #expect(actions.contains(SMA.suppress))
    #expect(actions.contains(SMA.notifyStateChange))
}

@Test func smBlacklistAndDiscardFromRecording() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .recording, on: .blacklistAndDiscard, context: ctx)
    #expect(state == .idle)
    #expect(actions.contains(SMA.discardRecording))
    #expect(actions.contains(SMA.notifyStateChange))
}

@Test func smBlacklistAndDiscardFromStopping() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .stopping, on: .blacklistAndDiscard, context: ctx)
    #expect(state == .idle)
    #expect(actions.contains(SMA.cancelGracePeriod))
    #expect(actions.contains(SMA.discardRecording))
    #expect(actions.contains(SMA.notifyStateChange))
}

// MARK: - shutdown

@Test func smShutdownFromRecording() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .recording, on: .shutdown, context: ctx)
    #expect(state == .idle)
    #expect(actions.contains(SMA.cancelConsentTimer))
    #expect(actions.contains(SMA.cancelGracePeriod))
    #expect(actions.contains(SMA.cancelConfirmationTimer))
    #expect(actions.contains(SMA.clearSuppression))
    #expect(actions.contains(SMA.notifyStateChange))
}

@Test func smShutdownFromStopping() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .stopping, on: .shutdown, context: ctx)
    #expect(state == .idle)
    #expect(actions.contains(SMA.notifyStateChange))
}

@Test func smShutdownFromIdle() {
    let ctx = makeContext()
    let (state, actions) = StateMachine.transition(from: .idle, on: .shutdown, context: ctx)
    #expect(state == .idle)
    #expect(actions.contains(SMA.notifyStateChange))
}

// MARK: - gracePeriodExpired notifyStateChange

@Test func smGracePeriodExpiredConfirmedNotifiesStateChange() {
    let ctx = makeContext(recordingConfirmed: true)
    let (state, actions) = StateMachine.transition(from: .stopping, on: .gracePeriodExpired, context: ctx)
    #expect(state == .idle)
    #expect(actions.contains(SMA.stopRecording))
    #expect(actions.contains(SMA.notifyStateChange))
}

@Test func smGracePeriodExpiredUnconfirmedNotifiesStateChange() {
    let ctx = makeContext(recordingConfirmed: false)
    let (state, actions) = StateMachine.transition(from: .stopping, on: .gracePeriodExpired, context: ctx)
    #expect(state == .idle)
    #expect(actions.contains(SMA.discardRecording))
    #expect(actions.contains(SMA.suppress))
    #expect(actions.contains(SMA.notifyStateChange))
}
