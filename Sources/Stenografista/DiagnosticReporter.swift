import Foundation

public final class DiagnosticReporter: @unchecked Sendable {
    public static let shared = DiagnosticReporter()

    public let reportsDirectory: String

    private let launchTime = Date()

    private let queue = DispatchQueue(label: "com.pantafive.stenografista.diagnostics")

    private static let filenameFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH_mm_ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private static let contentFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    public init() {
        let appSupport = NSHomeDirectory() + "/Library/Application Support/Stenografista"
        self.reportsDirectory = appSupport + "/Reports"
        try? FileManager.default.createDirectory(
            atPath: reportsDirectory,
            withIntermediateDirectories: true
        )
    }

    // MARK: - Public API

    public func writePipelineError(
        stage: PipelineStage,
        error: String,
        context: [String: String] = [:],
        appState: String? = nil
    ) {
        queue.async { [self] in
            let now = Date()
            let filename = Self.reportFilename(date: now, type: stage.reportType)
            let path = URL(fileURLWithPath: reportsDirectory).appendingPathComponent(filename).path

            var report = ""
            report += "=== PIPELINE ERROR: \(stage.displayName) ===\n"
            report += "Timestamp: \(Self.contentFormatter.string(from: now))\n"
            report += "Stage: \(stage.rawValue)\n"
            report += "Status: FAILED\n"
            report += "\n"

            if !context.isEmpty {
                report += "--- Recording Context ---\n"
                for (key, value) in context.sorted(by: { $0.key < $1.key }) {
                    report += "\(key): \(value)\n"
                }
                report += "\n"
            }

            report += "--- Error ---\n"
            report += "\(error)\n"
            report += "\n"

            report += formatSystemContext(appState: appState)

            writeReport(report, to: path)
            updateLatestSymlink(to: filename)
            Log.info("Diagnostic report written: \(filename)", tag: "Diagnostics")
        }
    }

    public func writeSessionSnapshot(
        recordingStart: Date?,
        recordingEnd: Date?,
        sourceApp: String?,
        mergedPath: String?,
        stages: [(name: String, status: String, duration: TimeInterval?)],
        warnings: [String] = [],
        appState: String? = nil
    ) {
        queue.async { [self] in
            let now = Date()
            let filename = Self.reportFilename(date: now, type: "session")
            let path = URL(fileURLWithPath: reportsDirectory).appendingPathComponent(filename).path
            var report = "=== SESSION SNAPSHOT ===\n"
            report += "Timestamp: \(Self.contentFormatter.string(from: now))\n\n"
            report += buildSessionRecordingSection(
                now: now, start: recordingStart, end: recordingEnd,
                sourceApp: sourceApp, mergedPath: mergedPath
            )
            report += buildSessionPipelineSection(stages: stages, warnings: warnings)
            report += formatSystemContext(appState: appState)
            writeReport(report, to: path)
            Log.info("Session snapshot written: \(filename)", tag: "Diagnostics")
        }
    }

    private func buildSessionRecordingSection(
        now _: Date, start: Date?, end: Date?, sourceApp: String?, mergedPath: String?
    ) -> String {
        var report = "--- Recording ---\n"
        if let start { report += "Started: \(Self.contentFormatter.string(from: start))\n" }
        if let end { report += "Ended: \(Self.contentFormatter.string(from: end))\n" }
        if let start, let end {
            report += "Duration: \(Self.formatDuration(end.timeIntervalSince(start)))\n"
        }
        if let app = sourceApp { report += "Source app: \(app)\n" }
        if let merged = mergedPath {
            report += "Output: \(merged)\n"
            let fm = FileManager.default
            if let attrs = try? fm.attributesOfItem(atPath: merged),
               let size = attrs[.size] as? Int64 {
                report += "Merged file size: \(Self.formatBytes(size))\n"
            }
        }
        return report + "\n"
    }

    private func buildSessionPipelineSection(
        stages: [(name: String, status: String, duration: TimeInterval?)],
        warnings: [String]
    ) -> String {
        var report = ""
        if !stages.isEmpty {
            report += "--- Pipeline Stages ---\n"
            for stage in stages {
                var line = "\(stage.name): \(stage.status)"
                if let dur = stage.duration { line += " (\(Self.formatDuration(dur)))" }
                report += "\(line)\n"
            }
            report += "\n"
        }
        if !warnings.isEmpty {
            report += "--- Warnings ---\n"
            for warning in warnings { report += "- \(warning)\n" }
            report += "\n"
        }
        return report
    }

    public func writeTapWatchdogEvent(
        event: String,
        consecutiveZeroBuffers: Int,
        cooldown: TimeInterval,
        processesPlaying: Bool,
        recoveryResult: String? = nil
    ) {
        queue.async { [self] in
            let now = Date()
            let filename = Self.reportFilename(date: now, type: "tap_watchdog")
            let path = URL(fileURLWithPath: reportsDirectory).appendingPathComponent(filename).path

            var report = "=== TAP WATCHDOG EVENT ===\n"
            report += "Timestamp: \(Self.contentFormatter.string(from: now))\n"
            report += "Event: \(event)\n"
            report += "\n"
            report += "--- Detection ---\n"
            report += "Consecutive zero buffers: \(consecutiveZeroBuffers)\n"
            report += "Current cooldown: \(String(format: "%.0f", cooldown))s\n"
            report += "Processes playing audio: \(processesPlaying)\n"
            if let result = recoveryResult {
                report += "Recovery result: \(result)\n"
            }
            report += "\n"
            report += formatSystemContext(appState: nil)

            writeReport(report, to: path)
            updateLatestSymlink(to: filename)
            Log.info("Tap watchdog report written: \(filename)", tag: "Diagnostics")
        }
    }

    public func cleanOldReports(olderThanDays days: Int = 30) {
        queue.async { [self] in
            let fm = FileManager.default
            let url = URL(fileURLWithPath: reportsDirectory)

            guard let contents = try? fm.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.creationDateKey],
                options: .skipsHiddenFiles
            ) else { return }

            let threshold = Date().addingTimeInterval(-Double(days) * 86400)
            var deleted = 0

            for fileURL in contents {
                guard fileURL.pathExtension == "txt" else { continue }
                if let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
                   let date = attrs[.creationDate] as? Date,
                   date < threshold {
                    try? fm.removeItem(at: fileURL)
                    deleted += 1
                }
            }

            if deleted > 0 {
                Log.info("Diagnostics: cleaned \(deleted) report(s) older than \(days) day(s)", tag: "Diagnostics")
            }
        }
    }

    // MARK: - System Context

    private func formatSystemContext(appState: String?) -> String {
        var ctx = "--- System State ---\n"
        ctx += "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)\n"
        ctx += "Hardware: \(Self.hardwareModel())\n"
        ctx += "RAM: \(Self.totalRAM())\n"
        ctx += "Disk free: \(Self.diskFreeSpace())\n"
        ctx += "App version: \(appVersion) (\(buildInfo))\n"
        ctx += "App uptime: \(Self.formatDuration(Date().timeIntervalSince(launchTime)))\n"
        if let state = appState {
            ctx += "App state: \(state)\n"
        }
        return ctx
    }

    // MARK: - File I/O (must be called on queue)

    private func writeReport(_ content: String, to path: String) {
        do {
            try content.write(toFile: path, atomically: true, encoding: .utf8)
        } catch {
            Log.info("Failed to write diagnostic report: \(error)", tag: "Diagnostics")
        }
    }

    private func updateLatestSymlink(to filename: String) {
        let symlinkPath = URL(fileURLWithPath: reportsDirectory).appendingPathComponent("latest").path
        let fm = FileManager.default
        try? fm.removeItem(atPath: symlinkPath)
        try? fm.createSymbolicLink(atPath: symlinkPath, withDestinationPath: filename)
    }

    // MARK: - Report Filename

    static func reportFilename(date: Date, type: String) -> String {
        let timestamp = filenameFormatter.string(from: date)
        return "\(timestamp)_\(type).txt"
    }

    // MARK: - Formatting Helpers

    static func formatDuration(_ seconds: TimeInterval) -> String {
        let totalSeconds = Int(seconds)
        if totalSeconds < 60 {
            return "\(totalSeconds)s"
        }
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let secs = totalSeconds % 60
        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }
        return "\(minutes)m \(secs)s"
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    // MARK: - System Info Helpers

    static func hardwareModel() -> String {
        var size: Int = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        guard size > 0 else { return "Unknown" }
        var result = [CChar](repeating: 0, count: size)
        sysctlbyname("machdep.cpu.brand_string", &result, &size, nil, 0)
        return String(cString: result)
    }

    static func totalRAM() -> String {
        let bytes = ProcessInfo.processInfo.physicalMemory
        return formatBytes(Int64(bytes))
    }

    static func diskFreeSpace() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let attrs = try? FileManager.default.attributesOfFileSystem(forPath: home.path),
              let freeSpace = attrs[.systemFreeSize] as? Int64 else {
            return "Unknown"
        }
        return formatBytes(freeSpace)
    }

    // MARK: - Crash Handler Support

    public func prepareCrashReportFd() -> (fd: Int32, path: String)? {
        let now = Date()
        let filename = Self.reportFilename(date: now, type: "crash")
        let path = URL(fileURLWithPath: reportsDirectory).appendingPathComponent(filename).path

        FileManager.default.createFile(atPath: path, contents: nil)
        let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard fd >= 0 else { return nil }

        return (fd, path)
    }
}

// MARK: - Pipeline Stage

public enum PipelineStage: String, Sendable {
    case merge
    case stt
    case vad
    case diarize
    case align
    case reconstruct
    case summary
    case io

    public var reportType: String {
        rawValue + "_error"
    }

    public var displayName: String {
        switch self {
        case .merge: return "Audio Merge"
        case .stt: return "STT"
        case .vad: return "VAD"
        case .diarize: return "Diarization"
        case .align: return "Forced Alignment"
        case .reconstruct: return "Transcript Reconstruction"
        case .summary: return "Summarization"
        case .io: return "File I/O"
        }
    }
}
