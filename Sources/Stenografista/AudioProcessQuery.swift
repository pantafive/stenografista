import AppKit
import CoreAudio

public enum AudioProcessQuery {
    static let micMonitorExclusions: Set<String> = ["dev.pantafive.fader", "com.apple.CoreSpeech"]

    static func appName(bundleID: String) -> String {
        let family = TapScope.family(of: bundleID)
        let parts = family.split(separator: ".")
        let parents = stride(from: parts.count - 1, to: 2, by: -1).map { parts.prefix($0).joined(separator: ".") }
        for id in [family] + parents {
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { continue }
            let name = FileManager.default.displayName(atPath: app.path)
            return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
        }
        let lastPart = parts.last ?? ""
        return lastPart.prefix(1).uppercased() + lastPart.dropFirst()
    }

    static func excludingMicMonitors(_ apps: [TriggeringApp]) -> [TriggeringApp] {
        apps.filter { !micMonitorExclusions.contains($0.bundleID) }
    }

    private static let processObjectListSelector: AudioObjectPropertySelector = 0x70727323
    private static let processPIDSelector: AudioObjectPropertySelector = 0x70706964
    private static let processBundleIDSelector: AudioObjectPropertySelector = 0x70626964
    private static let processIsRunningInputSelector: AudioObjectPropertySelector = 0x70697269
    private static let processIsRunningOutputSelector: AudioObjectPropertySelector = 0x7069726F

    public static func appsUsingMicInput(verbose: Bool = true) -> [TriggeringApp] {
        let processIDs = getProcessObjectList()
        guard !processIDs.isEmpty else {
            if verbose { Log.info("No audio process objects found", tag: "AudioProcessQuery") }
            return []
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier

        var results: [TriggeringApp] = []

        for processID in processIDs {
            guard isRunningInput(processID) else { continue }

            let pid = getPID(processID)
            guard pid != ownPID else { continue }
            guard pid > 0 else { continue }

            if let runningApp = NSRunningApplication(processIdentifier: pid) {
                let name = runningApp.localizedName ?? runningApp.bundleIdentifier.map(appName(bundleID:)) ?? "PID \(pid)"
                let bundleID = runningApp.bundleIdentifier ?? "pid.\(pid)"

                let systemBundlePrefixes = ["com.apple.controlcenter", "com.apple.dock",
                                            "com.apple.finder", "com.apple.loginwindow",
                                            "com.apple.WindowManager", "com.apple.notificationcenterui",
                                            "com.apple.systemuiserver"]
                if systemBundlePrefixes.contains(where: { bundleID.hasPrefix($0) }) {
                    continue
                }

                results.append(TriggeringApp(bundleID: bundleID, name: name))
                if verbose { Log.info("Found mic-using app: \(name) (\(bundleID), pid=\(pid))", tag: "AudioProcessQuery") }
            } else {
                if let bundleID = getBundleID(processID) {
                    results.append(TriggeringApp(bundleID: bundleID, name: appName(bundleID: bundleID)))
                    if verbose { Log.info("Found mic-using process via CoreAudio: \(bundleID) (pid=\(pid))", tag: "AudioProcessQuery") }
                } else if verbose {
                    Log.info("Found mic-using process with pid=\(pid) but no bundle ID", tag: "AudioProcessQuery")
                }
            }
        }

        let filtered = excludingMicMonitors(results)
        if verbose {
            for app in results where !filtered.contains(where: { $0.bundleID == app.bundleID }) {
                Log.info("Ignoring mic user that never holds a call: \(app.name) (\(app.bundleID))", tag: "AudioProcessQuery")
            }
        }
        return filtered
    }

    public static func bundleIDsPlayingOutput() -> Set<String> {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var result: Set<String> = []
        for processID in getProcessObjectList() where isRunningOutput(processID) {
            let pid = getPID(processID)
            guard pid != ownPID, pid > 0 else { continue }
            if let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? getBundleID(processID) {
                result.insert(bundleID)
            }
        }
        return result
    }

    static func audioProcesses() -> [AudioProcessEntry] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return getProcessObjectList().compactMap { object in
            let pid = getPID(object)
            guard pid != ownPID, pid > 0,
                  let bundleID = getBundleID(object) ?? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
                  !bundleID.isEmpty else { return nil }
            return AudioProcessEntry(object: object, bundleID: bundleID, playing: isRunningOutput(object))
        }
    }

    public static func anyProcessPlayingAudio(except excluded: [AudioObjectID]) -> Bool {
        let processIDs = getProcessObjectList()
        let ownPID = ProcessInfo.processInfo.processIdentifier

        for processID in processIDs {
            guard !excluded.contains(processID), isRunningOutput(processID) else { continue }
            let pid = getPID(processID)
            guard pid != ownPID, pid > 0 else { continue }
            return true
        }
        return false
    }

    // MARK: - CoreAudio HAL Helpers

    private static func getProcessObjectList() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: processObjectListSelector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize
        )
        guard sizeStatus == noErr, dataSize > 0 else {
            Log.info("Failed to get process object list size: \(sizeStatus)", tag: "AudioProcessQuery")
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var processIDs = [AudioObjectID](repeating: 0, count: count)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &processIDs
        )
        guard status == noErr else {
            Log.info("Failed to get process object list: \(status)", tag: "AudioProcessQuery")
            return []
        }

        return processIDs
    }

    private static func isRunningInput(_ processID: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: processIsRunningInputSelector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var isRunning: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(processID, &address, 0, nil, &size, &isRunning)
        guard status == noErr else { return false }
        return isRunning != 0
    }

    private static func isRunningOutput(_ processID: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: processIsRunningOutputSelector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var isRunning: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(processID, &address, 0, nil, &size, &isRunning)
        guard status == noErr else { return false }
        return isRunning != 0
    }

    private static func getPID(_ processID: AudioObjectID) -> pid_t {
        var address = AudioObjectPropertyAddress(
            mSelector: processPIDSelector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var pid: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        let status = AudioObjectGetPropertyData(processID, &address, 0, nil, &size, &pid)
        guard status == noErr else { return 0 }
        return pid
    }

    private static func getBundleID(_ processID: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: processBundleIDSelector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var bundleID: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>>.size)
        let status = AudioObjectGetPropertyData(processID, &address, 0, nil, &size, &bundleID)
        guard status == noErr else { return nil }
        return bundleID?.takeRetainedValue() as String?
    }
}
