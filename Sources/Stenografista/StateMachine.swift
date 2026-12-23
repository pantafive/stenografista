import Foundation

public enum StateMachine {
    // MARK: - Event

    public enum Event: Equatable {
        case micActivated
        case micDeactivated
        case manualStart
        case manualStop
        case userApproved(TriggeringApp?)
        case userDeclined
        case consentTimeout
        case confirmRecording
        case discardRecording
        case gracePeriodExpired
        case recordingStartFailed
        case blacklistAndDiscard
        case shutdown
    }

    // MARK: - Action

    public enum Action: Equatable {
        case setMicActive(Bool)
        case notifyStateChange
        case startConsentTimer(TimeInterval)
        case cancelConsentTimer
        case startGracePeriod(TimeInterval)
        case cancelGracePeriod
        case cancelConfirmationTimer
        case startRecording(TriggeringApp?)
        case startManualRecording
        case stopRecording
        case discardRecording
        case markConfirmed
        case suppress
        case clearSuppression
        case setTriggeringApp(TriggeringApp?)
        case clearTriggeringApp
    }

    // MARK: - Context

    public struct Context {
        public let isMonitoring: Bool
        public let suppressRecording: Bool
        public let recordingConfirmed: Bool
        public let isRecordingUntilStopped: Bool
        public let consentTimeoutSeconds: TimeInterval
        public let gracePeriodSeconds: TimeInterval

        public init(
            isMonitoring: Bool,
            suppressRecording: Bool,
            recordingConfirmed: Bool,
            isRecordingUntilStopped: Bool,
            consentTimeoutSeconds: TimeInterval,
            gracePeriodSeconds: TimeInterval
        ) {
            self.isMonitoring = isMonitoring
            self.suppressRecording = suppressRecording
            self.recordingConfirmed = recordingConfirmed
            self.isRecordingUntilStopped = isRecordingUntilStopped
            self.consentTimeoutSeconds = consentTimeoutSeconds
            self.gracePeriodSeconds = gracePeriodSeconds
        }
    }

    // MARK: - Transition

    // swiftlint:disable cyclomatic_complexity - exhaustive state machine dispatch; each case is a single transition
    public static func transition(
        from state: App.State,
        on event: Event,
        context: Context
    ) -> (state: App.State, actions: [Action]) {
        switch (state, event) {
        // MARK: idle transitions

        case (.idle, .micActivated):
            if context.suppressRecording {
                return (.idle, [.setMicActive(true)])
            }
            return (.pendingConsent, [
                .setMicActive(true),
                .notifyStateChange,
                .startConsentTimer(context.consentTimeoutSeconds)
            ])

        case (.idle, .micDeactivated):
            return (.idle, [
                .setMicActive(false),
                .clearSuppression,
                .notifyStateChange
            ])

        case (.idle, .manualStart):
            guard context.isMonitoring else {
                return (.idle, [])
            }
            return (.recording, [
                .clearSuppression,
                .clearTriggeringApp,
                .startManualRecording,
                .markConfirmed,
                .notifyStateChange
            ])

        // MARK: pendingConsent transitions

        case (.pendingConsent, .micActivated):
            return (.pendingConsent, [.setMicActive(true)])

        case (.pendingConsent, .micDeactivated):
            return (.idle, [
                .setMicActive(false),
                .clearSuppression,
                .cancelConsentTimer,
                .notifyStateChange
            ])

        case (.pendingConsent, .userApproved(let app)):
            return (.recording, [
                .cancelConsentTimer,
                .setTriggeringApp(app),
                .startRecording(app),
                .markConfirmed,
                .notifyStateChange
            ])

        case (.pendingConsent, .userDeclined):
            return (.idle, [
                .cancelConsentTimer,
                .suppress,
                .notifyStateChange
            ])

        case (.pendingConsent, .consentTimeout):
            return (.idle, [
                .suppress,
                .notifyStateChange
            ])

        case (.pendingConsent, .manualStart):
            return (.recording, [
                .cancelConsentTimer,
                .clearSuppression,
                .clearTriggeringApp,
                .startManualRecording,
                .markConfirmed,
                .notifyStateChange
            ])

        case (.pendingConsent, .manualStop):
            return (.idle, [
                .cancelConsentTimer,
                .notifyStateChange
            ])

        // MARK: recording transitions

        case (.recording, .micActivated):
            return (.recording, [.setMicActive(true)])

        case (.recording, .micDeactivated):
            if context.isRecordingUntilStopped {
                return (.recording, [.setMicActive(false)])
            }
            return (.stopping, [
                .setMicActive(false),
                .clearSuppression,
                .startGracePeriod(context.gracePeriodSeconds),
                .notifyStateChange
            ])

        case (.recording, .manualStop):
            return (.idle, [
                .cancelGracePeriod,
                .stopRecording,
                .notifyStateChange
            ])

        case (.recording, .confirmRecording):
            return (.recording, [
                .cancelConfirmationTimer,
                .markConfirmed,
                .clearSuppression
            ])

        case (.recording, .discardRecording):
            return (.idle, [
                .discardRecording,
                .suppress,
                .notifyStateChange
            ])

        case (.recording, .recordingStartFailed):
            return (.idle, [
                .notifyStateChange
            ])

        // MARK: stopping transitions

        case (.stopping, .micActivated):
            return (.recording, [
                .setMicActive(true),
                .cancelGracePeriod,
                .notifyStateChange
            ])

        case (.stopping, .micDeactivated):
            return (.stopping, [
                .setMicActive(false),
                .clearSuppression,
                .notifyStateChange
            ])

        case (.stopping, .gracePeriodExpired):
            if context.recordingConfirmed {
                return (.idle, [.stopRecording, .notifyStateChange])
            }
            return (.idle, [.discardRecording, .suppress, .notifyStateChange])

        case (.stopping, .manualStop):
            return (.idle, [
                .cancelGracePeriod,
                .stopRecording,
                .notifyStateChange
            ])

        case (.stopping, .confirmRecording):
            return (.stopping, [
                .cancelConfirmationTimer,
                .markConfirmed,
                .clearSuppression
            ])

        case (.stopping, .discardRecording):
            return (.idle, [
                .cancelGracePeriod,
                .discardRecording,
                .suppress,
                .notifyStateChange
            ])

        // MARK: blacklistAndDiscard — cancel consent or discard active recording

        case (.pendingConsent, .blacklistAndDiscard):
            return (.idle, [
                .cancelConsentTimer,
                .suppress,
                .notifyStateChange
            ])

        case (.recording, .blacklistAndDiscard):
            return (.idle, [
                .discardRecording,
                .suppress,
                .notifyStateChange
            ])

        case (.stopping, .blacklistAndDiscard):
            return (.idle, [
                .cancelGracePeriod,
                .discardRecording,
                .suppress,
                .notifyStateChange
            ])

        // MARK: shutdown — full app stop from any state

        case (_, .shutdown):
            return (.idle, [
                .cancelConsentTimer,
                .cancelGracePeriod,
                .cancelConfirmationTimer,
                .clearSuppression,
                .notifyStateChange
            ])

        // MARK: default (unhandled event for current state)

        default:
            return (state, [])
        }
    }
    // swiftlint:enable cyclomatic_complexity
}

// MARK: - TriggeringApp Equatable

extension TriggeringApp: Equatable {
    public static func == (lhs: TriggeringApp, rhs: TriggeringApp) -> Bool {
        lhs.bundleID == rhs.bundleID && lhs.name == rhs.name
    }
}
