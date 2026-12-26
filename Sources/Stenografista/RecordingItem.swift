import AVFoundation
import Foundation

public struct RecordingItem: Sendable {
    public enum CaptureStage: Sendable {
        case recording, merging
    }

    public var timestamp: Date
    public let timestampString: String
    public let mergedPath: String
    public let hasMic: Bool
    public let hasSystem: Bool
    public var hasTranscript: Bool
    public var hasSummary: Bool
    public let hasAudio: Bool
    public var duration: TimeInterval?

    public var title: String?
    var placeholderTitle: String?
    public var sourceAppName: String?
    public var sourceAppBundleID: String?
    public var dateSource: RecordingMetadata.DateSource?
    public var isImported = false
    public var importedFilename: String?
    public var importedPath: String?

    public var processingTerminal: RecordingMetadata.ProcessingStatus.Terminal?
    public var processingReason: String?
    public var autoSummary = true
    public var isLocked = false
    public var captureStage: CaptureStage?

    var name: String? { title ?? importedFilename ?? placeholderTitle }

    // MARK: - Derived paths

    public var transcriptPath: String { PathUtils.transcriptPath(for: mergedPath) }
    public var summaryPath: String { PathUtils.summaryPath(for: mergedPath) }

    // MARK: - Scanning

    public static func scanDirectory(_ directoryPath: String, registry: SpeakerRegistering? = nil) -> [Self] {
        var items = scanDirectoryFast(directoryPath)
        enrichMetadata(items: &items, directoryPath: directoryPath, registry: registry)
        return items
    }

    static func scanLibrary(
        _ directoryPath: String, capturing: [String: CaptureStage], registry: SpeakerRegistering? = nil
    ) -> [Self] {
        var items = scanDirectoryFast(directoryPath, capturing: capturing)
        enrichMetadata(items: &items, directoryPath: directoryPath, registry: registry)
        return items
    }

    public static func scanDirectoryFast(_ directoryPath: String, capturing: [String: CaptureStage]? = nil) -> [Self] {
        let fm = FileManager.default
        let url = URL(fileURLWithPath: directoryPath)

        guard let contents = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        ) else {
            return []
        }

        let filenameSet = Set(contents.map { $0.lastPathComponent })

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"

        var prefixSet = Set<String>()
        if let capturing {
            let captured = capturing.keys.map { URL(fileURLWithPath: $0) }.filter { $0.deletingLastPathComponent().path == url.path }
            prefixSet.formUnion(captured.map { PathUtils.timestampPrefix(fromMergedFilename: $0.lastPathComponent) })
            for side in ["_mic.wav", "_system.wav"] {
                prefixSet.formUnion(filenameSet.filter { $0.hasSuffix(side) }.map { String($0.dropLast(side.count)) })
            }
        }

        for name in filenameSet {
            if name.hasSuffix("_merged.m4a") {
                let prefix = PathUtils.timestampPrefix(fromMergedFilename: name)
                prefixSet.insert(prefix)
            } else if name.hasSuffix("_transcript.srt") {
                let prefix = String(name.dropLast("_transcript.srt".count))
                if !prefix.isEmpty {
                    prefixSet.insert(prefix)
                }
            }
        }

        var items: [Self] = []

        for prefix in prefixSet {
            let mergedPath = URL(fileURLWithPath: directoryPath).appendingPathComponent("\(prefix)_merged.m4a").path

            let timestamp = formatter.date(from: prefix) ?? Date(timeIntervalSince1970: 0)

            let captureStage = capturing?[mergedPath]
            var item = Self(
                timestamp: timestamp,
                timestampString: prefix,
                mergedPath: mergedPath,
                hasMic: filenameSet.contains("\(prefix)_mic.wav"),
                hasSystem: filenameSet.contains("\(prefix)_system.wav"),
                hasTranscript: filenameSet.contains("\(prefix)_transcript.srt"),
                hasSummary: filenameSet.contains("\(prefix)_summary.md"),
                hasAudio: captureStage == nil && filenameSet.contains("\(prefix)_merged.m4a"),
                duration: nil,
                title: nil,
                sourceAppName: nil,
                sourceAppBundleID: nil,
                importedFilename: nil,
                processingTerminal: nil,
                processingReason: nil
            )
            item.captureStage = captureStage
            item.isLocked = filenameSet.contains("\(prefix)_\(RecordingFiles.lockedSuffix)")
            items.append(item)
        }

        return items.sorted { $0.timestamp > $1.timestamp }
    }

    public static func enrichMetadata(items: inout [Self], directoryPath _: String, registry: SpeakerRegistering? = nil) {
        for i in items.indices {
            let metaPath = PathUtils.metaPath(for: items[i].mergedPath)
            let metadata = RecordingMetadataStore.load(from: metaPath)
            items[i].isImported = metadata?.isImported ?? false
            items[i].importedFilename = items[i].isImported ? metadata?.importInfo?.originalFilename : nil
            items[i].importedPath = metadata?.importInfo?.originalPath
            let sourceDate = libraryDate(for: items[i], metadata: metadata)
            items[i].timestamp = sourceDate.date
            items[i].dateSource = sourceDate.source
            if let meta = metadata {
                items[i].title = meta.title
                items[i].sourceAppName = meta.sourceApp?.displayName
                items[i].sourceAppBundleID = meta.sourceApp?.bundleID
                items[i].processingTerminal = meta.processing?.terminal
                items[i].processingReason = meta.processing?.lastReason
                items[i].autoSummary = meta.autoSummary
            }
            if items[i].name == nil {
                items[i].placeholderTitle = RecordingTitle.placeholder(
                    for: items[i].mergedPath, metadata: metadata, appName: items[i].sourceAppName, registry: registry
                )
            }
        }
        items.sort { ($0.timestamp, $0.timestampString) > ($1.timestamp, $1.timestampString) }
    }

    private static func libraryDate(for item: Self, metadata: RecordingMetadata?) -> (date: Date, source: RecordingMetadata.DateSource?) {
        if let meta = metadata, meta.createdAt.timeIntervalSince1970 != 0, meta.dateSource != nil || meta.isImported {
            return (meta.createdAt, meta.dateSource)
        }
        if item.hasMic || item.hasSystem {
            let mic = PathUtils.derivedPath(from: item.mergedPath, suffix: "mic", ext: "wav")
            let system = PathUtils.derivedPath(from: item.mergedPath, suffix: "system", ext: "wav")
            if let date = MediaRecordingDate.captureDate(mic: URL(fileURLWithPath: mic), system: URL(fileURLWithPath: system)) {
                return (date, .file)
            }
        }
        if let meta = metadata, abs(meta.createdAt.timeIntervalSince(item.timestamp)) < 60 {
            return (meta.createdAt, nil)
        }
        if item.hasAudio, let date = MediaRecordingDate.archivedDate(for: URL(fileURLWithPath: item.mergedPath)) {
            return date
        }
        return (item.timestamp, nil)
    }

    /// Load duration from AVAsset asynchronously, calling completion on the main queue.
    public static func loadDuration(for mergedPath: String, completion: @escaping (TimeInterval?) -> Void) {
        let url = URL(fileURLWithPath: mergedPath)
        let asset = AVAsset(url: url)
        Task.detached(priority: .utility) {
            do {
                let duration = try await asset.load(.duration)
                let seconds = CMTimeGetSeconds(duration)
                let result: TimeInterval? = seconds.isFinite && seconds > 0 ? seconds : nil
                await MainActor.run { completion(result) }
            } catch {
                await MainActor.run { completion(nil) }
            }
        }
    }
}

// MARK: - Formatting helpers

extension RecordingItem {
    public var timeString: String {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        return fmt.string(from: timestamp)
    }

    public var durationString: String? {
        guard let d = duration else { return nil }
        let total = Int(d)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    public var fullDateTimeString: String {
        let fmt = DateFormatter()
        fmt.dateStyle = .full
        fmt.timeStyle = .medium
        return fmt.string(from: timestamp)
    }
}

// MARK: - Grouping

public enum RecordingGroup {
    case today
    case yesterday
    case date(Date)

    public var title: String {
        switch self {
        case .today: return "Today"
        case .yesterday: return "Yesterday"
        case .date(let d):
            return Self.dayTitle(d, now: Date())
        }
    }

    static func dayTitle(_ day: Date, now: Date, calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: day), to: calendar.startOfDay(for: now)).day ?? 0
        let template: String
        if days >= 0, days < 7 {
            template = "EEEE"
        } else if calendar.isDate(day, equalTo: now, toGranularity: .year) {
            template = "dMMMM"
        } else {
            template = "dMMMMyyyy"
        }
        return DayFormatters.shared.string(from: day, template: template, calendar: calendar)
    }
}

extension RecordingItem {
    public var group: RecordingGroup {
        let cal = Calendar.current
        if cal.isDateInToday(timestamp) { return .today }
        if cal.isDateInYesterday(timestamp) { return .yesterday }
        let startOfDay = cal.startOfDay(for: timestamp)
        return .date(startOfDay)
    }
}

private final class DayFormatters: @unchecked Sendable {
    static let shared = DayFormatters()

    private let lock = NSLock()
    private var formatters: [String: DateFormatter] = [:]

    func string(from date: Date, template: String, calendar: Calendar) -> String {
        let key = [template, calendar.identifier.debugDescription, calendar.timeZone.identifier,
                   calendar.locale?.identifier ?? Locale.current.identifier].joined(separator: "|")
        lock.lock()
        defer { lock.unlock() }
        if let formatter = formatters[key] { return formatter.string(from: date) }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        formatters[key] = formatter
        return formatter.string(from: date)
    }
}
