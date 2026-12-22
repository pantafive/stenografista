import Foundation

public struct SidebarStatus: Equatable {
    public enum Tone: Equatable {
        case neutral, listening, prompt, recording, warning, danger
    }

    public enum Action: Equatable {
        case recordNow, record, ignore, stop, discard, openPrivacySettings, showErrors, dismissNotice

        public var isDecision: Bool {
            switch self {
            case .recordNow, .record, .ignore, .stop, .discard, .dismissNotice: return true
            case .openPrivacySettings, .showErrors: return false
            }
        }
    }

    public enum Progress: Equatable {
        case indeterminate
        case fraction(Double)
    }

    public var tone: Tone
    public var title: String
    public var trailing: String?
    public var detail: String?
    public var progress: Progress?
    public var actions: [Action] = []
    public var prominent: Action?
    public var stopEnabled = true
    public var label: String?
    public var badge: String?
    public var compact: String?
    public var showsText = true

    public var itemTitle: String { label ?? title }
    public var compactTitle: String { compact ?? itemTitle }
    public var inlineActions: [Action] { actions.filter(\.isDecision) }
    public var primary: Action? { prominent ?? inlineActions.first { $0 == .recordNow } }

    public static let starting = Self(tone: .neutral, title: "Starting\u{2026}")

    public static let idleHint = "Recording starts when an app takes the microphone."
    public static let holdHint = "The microphone is off but the call still plays. Keeps recording up to 15 min."

    public static func make(
        _ s: AppState?, consentAppName: String? = nil, elapsed: TimeInterval? = nil, processingTitle: String? = nil
    ) -> Self {
        guard let s else { return .starting }
        if let denied = s.errors.first(where: { $0.kind == .missingPermissions }) {
            let live: [Action] = s.state == .recording || s.state == .stopping ? [.stop, .discard] : []
            var status = Self(tone: .danger, title: "Can\u{2019}t hear the call", detail: denied.message,
                              actions: [.openPrivacySettings] + live, prominent: live.isEmpty ? nil : .stop,
                              stopEnabled: s.state != .stopping)
            status.compact = "Can\u{2019}t hear"
            return status
        }
        switch s.state {
        case .pendingConsent:
            let who = consentAppName ?? "An app"
            var status = Self(tone: .prompt, title: "Record this call?", detail: "\(who) is using the microphone.",
                              actions: [.ignore, .record], prominent: .record)
            status.badge = consentAppName
            status.compact = "Record?"
            return status
        case .recording, .stopping:
            return recording(s, elapsed: elapsed)
        case .idle:
            return idle(s, processingTitle: processingTitle)
        }
    }

    private static func recording(_ s: AppState, elapsed: TimeInterval?) -> Self {
        let stopping = s.state == .stopping
        let title = stopping ? "Stopping\u{2026}" : "Recording \u{00B7} \(s.recordingAppName ?? "Manual")"
        let time = elapsed.map(elapsedText)
        let stopRule = s.isRecordingUntilStopped ? "stops only when you stop it" : "stops when the call ends"
        var status = Self(tone: .recording, title: title, detail: stopping ? time : time.map { "\($0) \u{00B7} \(stopRule)" },
                          actions: [.stop, .discard], prominent: .stop, stopEnabled: !stopping)
        status.label = stopping ? title : "Recording"
        status.badge = time
        status.compact = status.badge ?? status.label
        if !stopping, let problem = recordingProblem(in: s.errors) {
            status.tone = .warning
            status.title = problem.title
            status.detail = problem.detail
            status.label = nil
            status.badge = nil
            status.compact = problem.compact
        } else if s.isHoldingAfterMicRelease {
            status.detail = holdHint
            status.badge = "mic off"
        }
        return status
    }

    private static func recordingProblem(in errors: [AppError]) -> (title: String, detail: String, compact: String)? {
        func message(_ kind: AppErrorKind) -> String? { errors.first { $0.kind == kind }?.message }
        if let detail = message(.recordingNotSaved) {
            return ("The recording isn\u{2019}t being saved", detail, "Not saved")
        }
        if let detail = message(.callAudioMissing) {
            return ("The other side isn\u{2019}t being recorded", detail, "No audio")
        }
        if let detail = message(.microphoneMissing) {
            return ("Your microphone isn\u{2019}t being recorded", detail, "No mic")
        }
        if let detail = message(.farEndSilent) {
            return ("No audio from the other side", detail, "No audio")
        }
        return nil
    }

    private static func idle(_ s: AppState, processingTitle: String?) -> Self {
        if s.isMerging || s.isTranscribing || s.isSummarizing {
            let title = s.isMerging ? "Merging audio" : s.isSummarizing ? "Summarizing" : "Transcribing"
            let trailing = s.fileQueueTotal > 1 ? "\(s.fileQueueCurrent) of \(s.fileQueueTotal)" : nil
            var status = Self(tone: .neutral, title: title, trailing: trailing, detail: processingTitle,
                              progress: fraction(s.progressStatus).map(Progress.fraction) ?? .indeterminate,
                              actions: [.recordNow])
            status.badge = trailing
            return status
        }
        switch s.progressStatus {
        case .downloadingModel(let percent):
            return Self(tone: .neutral, title: "Downloading model", progress: .fraction(Double(percent) / 100),
                        actions: [.recordNow])
        case .loadingModelWeights, .loadingModels:
            return Self(tone: .neutral, title: "Loading model", progress: .indeterminate, actions: [.recordNow])
        default:
            break
        }
        if let countdown = s.retryCountdownText {
            return Self(tone: .neutral, title: countdown, actions: [.recordNow])
        }
        if s.memoryDeferredCount > 0 {
            return Self(tone: .neutral, title: "Waiting for memory", detail: "\(s.memoryDeferredCount) queued",
                        actions: [.recordNow])
        }
        if let first = s.errors.first {
            var status = Self(tone: .warning, title: first.kind.displayName,
                              trailing: s.errors.count > 1 ? "+\(s.errors.count - 1)" : nil,
                              detail: first.message, actions: [.showErrors, .recordNow])
            status.badge = status.trailing
            return status
        }
        if let notice = s.notice {
            return Self(tone: .neutral, title: notice.title, detail: notice.body, actions: [.dismissNotice, .recordNow])
        }
        var status = Self(tone: .listening, title: "Waiting for calls",
                          detail: s.lastDecision?.menuTitle() ?? idleHint, actions: [.recordNow])
        status.showsText = false
        return status
    }

    static func fraction(_ progress: PipelineProgress?) -> Double? {
        switch progress {
        case .transcribingPercent(let percent): return Double(percent) / 100
        case .transcribingChunk(let chunk, let total), .summarizingChunk(let chunk, let total):
            return total > 0 ? Double(chunk) / Double(total) : nil
        default: return nil
        }
    }

    public static func elapsedText(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval))
        let (hours, minutes, seconds) = (total / 3600, total / 60 % 60, total % 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }
}
