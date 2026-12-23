import CoreAudio
import Foundation

final class MicMonitor: MicMonitoring {
    weak var delegate: MicMonitorDelegate?

    private let config: Config
    private let pollInterval: TimeInterval
    private let micUsers: () -> [TriggeringApp]
    private let queue = DispatchQueue(label: "com.pantafive.stenografista.mic-monitor")
    private var monitoredDevices: Set<AudioObjectID> = []
    private(set) var isActive = false
    private var debounceWorkItem: DispatchWorkItem?
    private var isMonitoring = false

    private var deviceRunningListenerBlocks: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]
    private var deviceListListenerBlock: AudioObjectPropertyListenerBlock?
    private var defaultInputListenerBlock: AudioObjectPropertyListenerBlock?

    private var pollingTimer: DispatchSourceTimer?
    private var isPolling = false
    private var pollInProgress = false
    private var callAppBundleIDs: Set<String> = []
    private var callFamilies: [String] = []
    private var micReleasedAt: Date?
    private var callAudioHeardAt: () -> Date? = { nil }
    private var callWatch = CallWatch()

    init(
        config: Config,
        pollInterval: TimeInterval = 5,
        micUsers: @escaping () -> [TriggeringApp] = { AudioProcessQuery.appsUsingMicInput(verbose: false) }
    ) {
        self.config = config
        self.pollInterval = pollInterval
        self.micUsers = micUsers
    }

    // swiftlint:disable:next unneeded_throws_rethrows - required by MicMonitoring protocol
    func startMonitoring() throws {
        queue.sync {
            guard !isMonitoring else { return }
            isMonitoring = true

            installDeviceListListener()
            installDefaultInputDeviceListener()

            let devices = getAllInputDevices()
            for device in devices {
                installDeviceRunningListener(device)
            }

            log("Started monitoring \(devices.count) input device(s)")
            checkMicStatus()
        }
    }

    func stopMonitoring() {
        queue.sync {
            guard isMonitoring else { return }
            isMonitoring = false

            stopDeactivationPollingInternal()

            debounceWorkItem?.cancel()
            debounceWorkItem = nil

            for device in monitoredDevices {
                removeDeviceRunningListener(device)
            }
            monitoredDevices.removeAll()

            removeDeviceListListener()
            removeDefaultInputDeviceListener()

            isActive = false
            log("Stopped monitoring")
        }
    }

    // MARK: - Deactivation Polling

    func startDeactivationPolling(callFamilies: [String], callAudioHeardAt: @escaping () -> Date?) {
        queue.async { [weak self] in
            guard let self, self.isMonitoring else { return }

            self.stopDeactivationPollingInternal()
            self.callAppBundleIDs = []
            self.callFamilies = callFamilies
            self.micReleasedAt = nil
            self.callAudioHeardAt = callAudioHeardAt
            self.startPollingTimer { $0.pollOnce() }
            log("Deactivation polling started (\(self.pollInterval)s interval, process-level query)")
        }
    }

    func startCallWatch(excluding excludedApps: Set<String>, callAudioHeardAt: @escaping () -> Date?) {
        queue.async { [weak self] in
            guard let self, self.isMonitoring else { return }

            self.stopDeactivationPollingInternal()
            self.callWatch = CallWatch(excludedApps: excludedApps)
            self.callAudioHeardAt = callAudioHeardAt
            self.startPollingTimer { $0.watchCalls() }
            log("Call watch started (\(self.pollInterval)s interval, process-level query)")
        }
    }

    /// Must be called on queue.
    private func startPollingTimer(_ poll: @escaping (MicMonitor) -> Void) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + pollInterval, repeating: pollInterval)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            poll(self)
        }
        timer.resume()
        pollingTimer = timer
    }

    func stopDeactivationPolling() {
        queue.async { [weak self] in
            self?.stopDeactivationPollingInternal()
        }
    }

    /// Must be called on queue.
    private func stopDeactivationPollingInternal() {
        pollingTimer?.cancel()
        pollingTimer = nil
        isPolling = false
        pollInProgress = false
    }

    private func pollOnce() {
        guard isMonitoring, !pollInProgress else { return }
        pollInProgress = true
        isPolling = true

        let externalApps = CallApps.holding(micUsers(), families: callFamilies)
        let anyExternalActive = !externalApps.isEmpty
        callAppBundleIDs.formUnion(externalApps.map(\.bundleID))
        delegate?.micMonitorDidPoll(callApps: callAppBundleIDs)
        if anyExternalActive, micReleasedAt != nil {
            micReleasedAt = nil
            log("Mic re-acquired by \(externalApps.map(\.name).joined(separator: ", "))")
        }

        if !anyExternalActive, shouldHoldAfterMicRelease() {
            isPolling = false
            pollInProgress = false
            return
        }

        if !anyExternalActive {
            isActive = false
            isPolling = false
            pollInProgress = false
            log("Polling detected deactivation — no call app using mic")
            delegate?.micMonitorDidDetectDeactivation()
        } else {
            isActive = true
            isPolling = false
            pollInProgress = false
        }
    }

    private func watchCalls() {
        let before = callWatch.endedCall
        callWatch.observe(
            micApps: micUsers(),
            playingApps: AudioProcessQuery.bundleIDsPlayingOutput(),
            callAudioHeardAt: callAudioHeardAt(),
            now: Date()
        )
        guard callWatch.endedCall != before else { return }
        log(callWatch.endedCall.map { "\($0.appName) call ended, the manual recording goes on" } ?? "New call during the manual recording")
        delegate?.micMonitorDidChangeEndedCall(callWatch.endedCall)
    }

    private func shouldHoldAfterMicRelease() -> Bool {
        let now = Date()
        let releasedAt = micReleasedAt ?? now
        let silentFor = callAudioHeardAt().map { now.timeIntervalSince($0) } ?? .infinity
        let hold = MicReleasePolicy.shouldHold(
            callApps: callAppBundleIDs,
            playingApps: AudioProcessQuery.bundleIDsPlayingOutput(),
            releasedFor: now.timeIntervalSince(releasedAt),
            silentFor: silentFor
        )
        if !hold, micReleasedAt != nil, silentFor >= MicReleasePolicy.maxSilenceSeconds {
            log("Call audio silent for \(Int(MicReleasePolicy.maxSilenceSeconds))s — ending the hold")
        }
        if hold, micReleasedAt == nil {
            micReleasedAt = now
            log("Mic released but call app still playing (\(callAppBundleIDs.sorted().joined(separator: ", "))) — " +
                "keeping the recording for up to \(Int(MicReleasePolicy.maxHoldSeconds / 60)) min")
            delegate?.micMonitorDidHoldRecording(
                playingApps: callAppBundleIDs.sorted().map(AudioProcessQuery.appName(bundleID:))
            )
        }
        return hold
    }

    // MARK: - Device Enumeration

    private func getAllInputDevices() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var size: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size
        )
        guard status == noErr, size > 0 else { return [] }

        let deviceCount = Int(size) / MemoryLayout<AudioObjectID>.size
        var devices = [AudioObjectID](repeating: 0, count: deviceCount)
        status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &devices
        )
        guard status == noErr else { return [] }

        return devices.filter { hasInputChannels($0) && !isAggregateDevice($0) }
    }

    private func isAggregateDevice(_ deviceID: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transportType: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transportType)
        guard status == noErr else { return false }
        return transportType == kAudioDeviceTransportTypeAggregate
    }

    private func hasInputChannels(_ deviceID: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )

        var size: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size)
        guard status == noErr, size > 0 else { return false }

        let rawPointer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawPointer.deallocate() }
        let bufferListPointer = rawPointer.bindMemory(to: AudioBufferList.self, capacity: 1)

        let getStatus = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, bufferListPointer)
        guard getStatus == noErr else { return false }

        let bufferList = UnsafeMutableAudioBufferListPointer(bufferListPointer)
        var totalChannels: UInt32 = 0
        for buffer in bufferList {
            totalChannels += buffer.mNumberChannels
        }
        return totalChannels > 0
    }

    // MARK: - Device Running State

    private func isDeviceRunning(_ deviceID: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var isRunning: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &isRunning)
        guard status == noErr else { return false }
        return isRunning != 0
    }

    private func isAnyMicActive() -> Bool {
        for device in monitoredDevices where isDeviceRunning(device) {
            return true
        }
        return false
    }

    private func checkMicStatus() {
        guard !isPolling else { return }

        let anyActive = isAnyMicActive()
        log("checkMicStatus: anyActive=\(anyActive), isActive=\(isActive)")

        if anyActive, !isActive {
            log("Mic activation detected, debouncing for \(config.debounceSeconds)s")
            debounceWorkItem?.cancel()
            let workItem = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.queue.async {
                    guard self.isMonitoring else { return }
                    if self.isAnyMicActive() {
                        self.isActive = true
                        self.log("Mic activation confirmed after debounce")
                        self.delegate?.micMonitorDidDetectActivation()
                    } else {
                        self.log("Mic deactivated during debounce, ignoring")
                    }
                }
            }
            debounceWorkItem = workItem
            queue.asyncAfter(deadline: .now() + config.debounceSeconds, execute: workItem)
        } else if !anyActive, isActive {
            debounceWorkItem?.cancel()
            debounceWorkItem = nil
            isActive = false
            log("Mic deactivation detected")
            delegate?.micMonitorDidDetectDeactivation()
        }
    }

    // MARK: - Property Listeners

    private func installDeviceRunningListener(_ deviceID: AudioObjectID) {
        guard !monitoredDevices.contains(deviceID) else { return }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.isMonitoring else { return }
            self.checkMicStatus()
        }
        let status = AudioObjectAddPropertyListenerBlock(deviceID, &address, queue, block)

        if status == noErr {
            monitoredDevices.insert(deviceID)
            deviceRunningListenerBlocks[deviceID] = block
        } else {
            log("Failed to install running listener on device \(deviceID): \(status)")
        }
    }

    private func removeDeviceRunningListener(_ deviceID: AudioObjectID) {
        guard let block = deviceRunningListenerBlocks[deviceID] else { return }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        AudioObjectRemovePropertyListenerBlock(deviceID, &address, queue, block)
        deviceRunningListenerBlocks.removeValue(forKey: deviceID)
    }

    private func installDeviceListListener() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.isMonitoring else { return }
            self.refreshDeviceList()
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, queue, block
        )

        if status == noErr {
            deviceListListenerBlock = block
        }
    }

    private func removeDeviceListListener() {
        guard let block = deviceListListenerBlock else { return }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, queue, block
        )
        deviceListListenerBlock = nil
    }

    private func installDefaultInputDeviceListener() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.isMonitoring else { return }
            self.refreshDeviceList()
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, queue, block
        )

        if status == noErr {
            defaultInputListenerBlock = block
        }
    }

    private func removeDefaultInputDeviceListener() {
        guard let block = defaultInputListenerBlock else { return }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, queue, block
        )
        defaultInputListenerBlock = nil
    }

    // MARK: - Device List Refresh

    private func refreshDeviceList() {
        let currentDevices = Set(getAllInputDevices())
        let added = currentDevices.subtracting(monitoredDevices)
        let removed = monitoredDevices.subtracting(currentDevices)

        for device in removed {
            removeDeviceRunningListener(device)
            monitoredDevices.remove(device)
        }

        for device in added {
            installDeviceRunningListener(device)
        }

        if !added.isEmpty || !removed.isEmpty {
            log("Device list changed: \(monitoredDevices.count) input device(s) monitored")
        }

        checkMicStatus()
    }

    private func log(_ message: String) { Log.info(message, tag: "MicMonitor") }
}

enum MicReleasePolicy {
    static let maxHoldSeconds: TimeInterval = 15 * 60
    static let maxSilenceSeconds: TimeInterval = 60

    static func shouldHold(
        callApps: Set<String>, playingApps: Set<String>, releasedFor: TimeInterval, silentFor: TimeInterval
    ) -> Bool {
        releasedFor < maxHoldSeconds && silentFor < maxSilenceSeconds && !callApps.isDisjoint(with: playingApps)
    }
}
