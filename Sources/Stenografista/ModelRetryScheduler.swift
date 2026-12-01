import Foundation
import os

private let log = Logger(subsystem: "com.pantafive.stenografista", category: "ModelRetryScheduler")

public enum ModelKind: String, Sendable {
    case stt
    case summary
}

public final class ModelRetryScheduler {
    // MARK: - Public callbacks

    public var onCountdownTick: ((String?) -> Void)?

    public var onRetryNeeded: ((ModelKind) -> Void)?

    // MARK: - Configuration

    var backoffIntervals: [TimeInterval]

    private static let defaultBackoffIntervals: [TimeInterval] = [30, 60, 180, 300, 900, 1800]

    // MARK: - Private state (all access on ownerQueue)

    private struct KindState {
        var backoffStep: Int = 0
        var timer: DispatchSourceTimer?
        var deadline: Date?
        var retryable: Bool = true
        var staticMessage: String?
    }

    private var states: [ModelKind: KindState] = [:]
    private let timerQueue: DispatchQueue
    private let ownerQueue: DispatchQueue

    // MARK: - Init

    public init(queue: DispatchQueue = DispatchQueue(label: "com.pantafive.stenografista.ModelRetryScheduler.owner", qos: .utility)) {
        self.ownerQueue = queue
        self.backoffIntervals = Self.defaultBackoffIntervals
        self.timerQueue = DispatchQueue(label: "com.pantafive.stenografista.ModelRetryScheduler", qos: .utility)
    }

    deinit {
        for kind in [ModelKind.stt, .summary] {
            states[kind]?.timer?.cancel()
        }
    }

    // MARK: - Public API

    public func recordFailure(kind: ModelKind, error: Error, retryable: Bool) {
        ownerQueue.async { [weak self] in
            guard let self else { return }
            self.recordFailureOnOwnerQueue(kind: kind, error: error, retryable: retryable)
        }
    }

    private func recordFailureOnOwnerQueue(kind: ModelKind, error: Error, retryable: Bool) {
        var state = states[kind] ?? KindState()

        if !retryable {
            state.timer?.cancel()
            state.timer = nil
            state.deadline = nil
            state.retryable = false
            let msg = "\(kind.displayName) model unavailable"
            state.staticMessage = msg
            states[kind] = state
            log.warning("\(kind.rawValue) model non-retryable failure: \(error.localizedDescription, privacy: .public)")
            onCountdownTick?(msg)
            return
        }

        if state.timer != nil {
            log.debug("\(kind.rawValue) retry timer already running — ignoring duplicate failure")
            states[kind] = state
            return
        }

        state.retryable = true
        state.staticMessage = nil

        let step = state.backoffStep
        let interval = backoffIntervals[min(step, backoffIntervals.count - 1)]
        state.backoffStep = step + 1
        state.deadline = Date().addingTimeInterval(interval)

        log.info("\(kind.rawValue) model failed (step \(step)), scheduling retry in \(Int(interval))s")

        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        timer.schedule(deadline: .now() + 1, repeating: 1.0, leeway: .milliseconds(50))

        // state.deadline was just set above; always non-nil here
        // swiftlint:disable:next force_unwrapping
        let capturedDeadline = state.deadline!

        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.ownerQueue.async {
                let remaining = capturedDeadline.timeIntervalSinceNow
                if remaining <= 0 {
                    timer.cancel()
                    self.states[kind]?.timer = nil
                    self.states[kind]?.deadline = nil
                    log.info("\(kind.rawValue) retry countdown elapsed — firing onRetryNeeded")
                    self.emitCountdownTick()
                    self.onRetryNeeded?(kind)
                } else {
                    self.emitCountdownTick()
                }
            }
        }

        state.timer = timer
        states[kind] = state

        timer.resume()
    }

    public func recordSuccess(kind: ModelKind) {
        ownerQueue.async { [weak self] in
            guard let self else { return }
            self.cancelInternal(kind: kind)
            self.states[kind]?.backoffStep = 0
            self.states[kind]?.staticMessage = nil
            self.states[kind]?.retryable = true
            log.info("\(kind.rawValue) model loaded successfully — backoff reset")
            if !self.hasActiveCountdown {
                self.onCountdownTick?(nil)
            }
        }
    }

    public func cancel(kind: ModelKind) {
        ownerQueue.async { [weak self] in
            guard let self else { return }
            self.cancelInternal(kind: kind)
            self.states[kind]?.backoffStep = 0
            if !self.hasActiveCountdown {
                self.onCountdownTick?(nil)
            }
        }
    }

    public func cancelAll() {
        ownerQueue.async { [weak self] in
            guard let self else { return }
            for kind in [ModelKind.stt, .summary] {
                self.cancelInternal(kind: kind)
            }
            self.states.removeAll()
            self.onCountdownTick?(nil)
            log.debug("ModelRetryScheduler: all timers cancelled")
        }
    }

    // MARK: - Private helpers (must be called on ownerQueue)

    private func cancelInternal(kind: ModelKind) {
        states[kind]?.timer?.cancel()
        states[kind]?.timer = nil
        states[kind]?.deadline = nil
    }

    private var hasActiveCountdown: Bool {
        states.values.contains { $0.timer != nil }
    }

    private func emitCountdownTick() {
        var bestMessage: String?
        var bestRemaining: TimeInterval = .infinity

        for (kind, state) in states {
            if let deadline = state.deadline {
                let remaining = max(0, deadline.timeIntervalSinceNow)
                if remaining < bestRemaining {
                    bestRemaining = remaining
                    bestMessage = Self.formatCountdown(kind: kind, remaining: remaining)
                }
            } else if let msg = state.staticMessage {
                if bestMessage == nil {
                    bestMessage = msg
                }
            }
        }

        onCountdownTick?(bestMessage)
    }

    private static func formatCountdown(kind: ModelKind, remaining: TimeInterval) -> String {
        let secs = Int(remaining.rounded(.up))
        let m = secs / 60
        let s = secs % 60
        return "\(kind.displayName) model unavailable — retrying in \(m):\(String(format: "%02d", s))"
    }
}

// MARK: - ModelKind helpers

private extension ModelKind {
    var displayName: String {
        switch self {
        case .stt: return "Transcription"
        case .summary: return "Summary"
        }
    }
}
