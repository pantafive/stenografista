import Foundation

public final class OutputDirectoryWatcher {
    public enum PendingWork: Equatable {
        case merge(micPath: String, systemPath: String, outputPath: String)
        case transcribe(mergedPath: String)
        case summarize(mergedPath: String, srtPath: String)
        case generateTitle(mergedPath: String, summaryPath: String)
    }

    private let outputDirectory: String
    private let queue = DispatchQueue(label: "com.pantafive.stenografista.dir-watcher")
    private var timer: DispatchSourceTimer?
    private var scanHandler: (() -> Void)?

    let minFileAge: TimeInterval

    let scanInterval: TimeInterval

    public init(outputDirectory: String, scanInterval: TimeInterval = 30.0, minFileAge: TimeInterval = 60.0) {
        self.outputDirectory = outputDirectory
        self.scanInterval = scanInterval
        self.minFileAge = minFileAge
    }

    public func start(handler: @escaping () -> Void) {
        self.scanHandler = handler
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: scanInterval)
        timer.setEventHandler {
            handler()
        }
        timer.resume()
        self.timer = timer
        log("Started watching \(outputDirectory) every \(Int(scanInterval))s (first scan immediate)")
    }

    public func triggerScan() {
        queue.async { [weak self] in
            self?.scanHandler?()
        }
    }

    public func stop() {
        timer?.cancel()
        timer = nil
        log("Stopped watching")
    }

    public func scanOnce(
        transcriptionEnabled: Bool, summaryEnabled: Bool,
        excludePaths: Set<String> = [], readyPaths: Set<String> = []
    ) -> PendingWork? {
        let fm = FileManager.default

        guard let files = try? fm.contentsOfDirectory(atPath: outputDirectory) else { return nil }

        let now = Date()

        if let mergeWork = findMergeWork(in: files, excludePaths: excludePaths, now: now, fm: fm) {
            return mergeWork
        }

        let eligible = collectEligibleM4AFiles(
            from: files, excludePaths: excludePaths, readyPaths: readyPaths, now: now, fm: fm)

        if transcriptionEnabled {
            for entry in eligible where !fm.fileExists(atPath: entry.srtPath) {
                return .transcribe(mergedPath: entry.mergedPath)
            }
        }

        if summaryEnabled {
            for entry in eligible where fm.fileExists(atPath: entry.srtPath) && !fm.fileExists(atPath: entry.summaryPath)
                && Self.allowsAutoSummary(entry.mergedPath) {
                return .summarize(mergedPath: entry.mergedPath, srtPath: entry.srtPath)
            }
        }

        if summaryEnabled {
            for entry in eligible where fm.fileExists(atPath: entry.summaryPath) {
                let metaPath = PathUtils.metaPath(for: entry.mergedPath)
                if let meta = RecordingMetadataStore.load(from: metaPath) {
                    if meta.title != nil { continue }
                    if meta.titleEditedByUser { continue }
                    if !meta.autoSummary { continue }
                }
                guard hasSummaryText(atPath: entry.summaryPath) else { continue }
                return .generateTitle(mergedPath: entry.mergedPath, summaryPath: entry.summaryPath)
            }
        }

        return nil
    }

    private func findMergeWork(
        in files: [String],
        excludePaths: Set<String>,
        now: Date,
        fm: FileManager
    ) -> PendingWork? {
        for micFilename in files.filter({ $0.hasSuffix("_mic.wav") }).sorted() {
            let prefix = PathUtils.timestampPrefix(fromMicFilename: micFilename)
            let mergedFilename = "\(prefix)_merged.m4a"
            guard !files.contains(mergedFilename) else { continue }

            let outputDirURL = URL(fileURLWithPath: outputDirectory)
            let micPath = outputDirURL.appendingPathComponent(micFilename).path
            let mergedPath = outputDirURL.appendingPathComponent(mergedFilename).path

            guard !excludePaths.contains(mergedPath) else { continue }
            guard !isFileTooYoung(atPath: micPath, now: now, fm: fm) else { continue }

            let systemFilename = "\(prefix)_system.wav"
            let systemPath = outputDirURL.appendingPathComponent(systemFilename).path
            return .merge(micPath: micPath, systemPath: systemPath, outputPath: mergedPath)
        }
        return nil
    }

    private func collectEligibleM4AFiles(
        from files: [String],
        excludePaths: Set<String>,
        readyPaths: Set<String>,
        now: Date,
        fm: FileManager
    ) -> [(mergedPath: String, srtPath: String, summaryPath: String)] {
        files
            .filter { $0.hasSuffix("_merged.m4a") }
            .sorted()
            .compactMap { filename -> (mergedPath: String, srtPath: String, summaryPath: String)? in
                let mergedPath = URL(fileURLWithPath: outputDirectory).appendingPathComponent(filename).path
                guard readyPaths.contains(mergedPath) || !isFileTooYoung(atPath: mergedPath, now: now, fm: fm) else {
                    return nil
                }
                guard !excludePaths.contains(mergedPath) else { return nil }
                let srtPath = PathUtils.transcriptPath(for: mergedPath)
                let summaryPath = PathUtils.summaryPath(for: mergedPath)
                return (mergedPath, srtPath, summaryPath)
            }
    }

    static func allowsAutoSummary(_ mergedPath: String) -> Bool {
        RecordingMetadataStore.load(from: PathUtils.metaPath(for: mergedPath))?.autoSummary != false
    }

    private func hasSummaryText(atPath path: String) -> Bool {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return false }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func isFileTooYoung(atPath path: String, now: Date, fm: FileManager) -> Bool {
        guard let attrs = try? fm.attributesOfItem(atPath: path),
              let modDate = attrs[.modificationDate] as? Date else { return false }
        return now.timeIntervalSince(modDate) < minFileAge
    }

    public func countPendingFiles(
        transcriptionEnabled: Bool, summaryEnabled: Bool,
        excludePaths: Set<String> = [], readyPaths: Set<String> = []
    ) -> Int {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(atPath: outputDirectory) else { return 0 }

        let now = Date()
        var count = 0

        let micFiles = files.filter { $0.hasSuffix("_mic.wav") }
        for micFilename in micFiles {
            let prefix = PathUtils.timestampPrefix(fromMicFilename: micFilename)
            let mergedFilename = "\(prefix)_merged.m4a"
            if files.contains(mergedFilename) { continue }

            let outputDirURL2 = URL(fileURLWithPath: outputDirectory)
            let micPath = outputDirURL2.appendingPathComponent(micFilename).path
            let mergedPath = outputDirURL2.appendingPathComponent(mergedFilename).path

            if excludePaths.contains(mergedPath) { continue }

            if let attrs = try? fm.attributesOfItem(atPath: micPath),
               let modDate = attrs[.modificationDate] as? Date,
               now.timeIntervalSince(modDate) < minFileAge {
                continue
            }
            count += 1
        }

        let mergedFiles = files.filter { $0.hasSuffix("_merged.m4a") }
        for filename in mergedFiles {
            let mergedPath = URL(fileURLWithPath: outputDirectory).appendingPathComponent(filename).path

            if !readyPaths.contains(mergedPath), isFileTooYoung(atPath: mergedPath, now: now, fm: fm) {
                continue
            }

            if excludePaths.contains(mergedPath) { continue }

            let srtPath = PathUtils.transcriptPath(for: mergedPath)
            let summaryPath = PathUtils.summaryPath(for: mergedPath)

            if transcriptionEnabled, !fm.fileExists(atPath: srtPath) {
                count += 1
            } else if summaryEnabled, fm.fileExists(atPath: srtPath), !fm.fileExists(atPath: summaryPath) {
                if Self.allowsAutoSummary(mergedPath) { count += 1 }
            } else if summaryEnabled, fm.fileExists(atPath: summaryPath) {
                let meta = RecordingMetadataStore.load(from: PathUtils.metaPath(for: mergedPath))
                if meta?.title == nil, meta?.titleEditedByUser != true, meta?.autoSummary != false,
                   hasSummaryText(atPath: summaryPath) {
                    count += 1
                }
            }
        }

        return count
    }

    private func log(_ message: String) { Log.info(message, tag: "DirWatcher") }
}
