import Foundation
@testable import Stenografista

final class MockMicMonitor: MicMonitoring {
    weak var delegate: MicMonitorDelegate?

    var isMonitoring = false
    var startMonitoringCallCount = 0
    var stopMonitoringCallCount = 0
    var deactivationPollingStarted = false
    var deactivationPollingStopped = false
    var pollingCallFamilies: [String] = []
    var callWatchStarted = false

    var micActiveOnStartup = false

    // swiftlint:disable:next unneeded_throws_rethrows - required by MicMonitoring protocol
    func startMonitoring() throws {
        startMonitoringCallCount += 1
        isMonitoring = true
        if micActiveOnStartup {
            delegate?.micMonitorDidDetectActivation()
        }
    }

    func stopMonitoring() {
        stopMonitoringCallCount += 1
        isMonitoring = false
    }

    func startDeactivationPolling(callFamilies: [String], callAudioHeardAt _: @escaping () -> Date?) {
        deactivationPollingStarted = true
        pollingCallFamilies = callFamilies
    }

    func startCallWatch(excluding _: Set<String>, callAudioHeardAt _: @escaping () -> Date?) {
        callWatchStarted = true
    }

    func stopDeactivationPolling() {
        deactivationPollingStopped = true
    }

    func simulateActivation() {
        delegate?.micMonitorDidDetectActivation()
    }

    func simulateDeactivation() {
        delegate?.micMonitorDidDetectDeactivation()
    }
}
