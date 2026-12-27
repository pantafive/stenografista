import Foundation

public enum RecordingMetadataStore {
    private static let lock = RecordingFiles.lock

    public static func load(from path: String) -> RecordingMetadata? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return RecordingMetadata.parse(yaml: String(data: data, encoding: .utf8) ?? wholeLines(data))
    }

    private static func wholeLines(_ data: Data) -> String {
        let headingWithoutName = ":"
        return data.split(separator: UInt8(ascii: "\n")).map { line in
            let isInsideASection = line.first == UInt8(ascii: " ")
            return String(data: line, encoding: .utf8) ?? (isInsideASection ? "" : headingWithoutName)
        }.joined(separator: "\n")
    }

    static func loadOrCreate(at path: String) -> RecordingMetadata {
        if let existing = load(from: path) { return existing }
        let suffix = "_meta.yaml"
        let prefix = path.hasSuffix(suffix) ? String(path.dropLast(suffix.count)) : path
        let merged = URL(fileURLWithPath: prefix + "_merged.m4a")
        let mic = URL(fileURLWithPath: prefix + "_mic.wav")
        let system = URL(fileURLWithPath: prefix + "_system.wav")
        if let date = MediaRecordingDate.captureDate(mic: mic, system: system) {
            var meta = RecordingMetadata(createdAt: date)
            meta.dateSource = .file
            return meta
        }
        if FileManager.default.fileExists(atPath: merged.path), let (date, source) = MediaRecordingDate.archivedDate(for: merged) {
            var meta = RecordingMetadata(createdAt: date)
            meta.dateSource = source
            return meta
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let date = formatter.date(from: URL(fileURLWithPath: prefix).lastPathComponent)
        return RecordingMetadata(createdAt: date ?? Date(timeIntervalSince1970: 0))
    }

    public static func save(_ metadata: RecordingMetadata, to path: String) throws {
        try RecordingFiles.write(to: path) {
            if isUnreadable(path) { UnreadableFile.setAside(path) }
            let yaml = metadata.toYAML()
            try yaml.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    private static func isUnreadable(_ path: String) -> Bool {
        let text = try? String(contentsOfFile: path, encoding: .utf8)
        return FileManager.default.fileExists(atPath: path) && text.flatMap(RecordingMetadata.parse(yaml:)) == nil
    }

    static func saveSourceDate(_ date: Date, source: RecordingMetadata.DateSource, at path: String) throws {
        lock.lock()
        defer { lock.unlock() }
        var meta = load(from: path) ?? RecordingMetadata(createdAt: date)
        if meta.dateSource == .media, source == .file { return }
        if meta.dateSource == source, abs(meta.createdAt.timeIntervalSince(date)) < 1 { return }
        meta.createdAt = date
        meta.dateSource = source
        try save(meta, to: path)
    }

    static func refreshImportSource(title: String?, sourcePath: String, at path: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard var meta = load(from: path), meta.isImported else { return }
        let previous = meta.importInfo
        let previousTitle = meta.title
        meta.applyImportSource(title: title, path: sourcePath)
        if previous != meta.importInfo || previousTitle != meta.title { try save(meta, to: path) }
    }

    @discardableResult
    public static func saveUserTitle(_ title: String?, to path: String) -> RecordingMetadata {
        lock.lock()
        defer { lock.unlock() }
        var meta = loadOrCreate(at: path)
        meta.title = title ?? meta.importInfo?.originalTitle ?? meta.generatedTitle
        meta.titleEditedByUser = title != nil
        try? save(meta, to: path)
        return meta
    }

    public static func resetTitle(at path: String) {
        lock.lock()
        defer { lock.unlock() }
        var meta = loadOrCreate(at: path)
        meta.title = meta.importInfo?.originalTitle
        meta.generatedTitle = nil
        meta.titleEditedByUser = false
        try? save(meta, to: path)
    }

    public static func setPipelineCancelled(_ cancelled: Bool, at path: String) {
        lock.lock()
        defer { lock.unlock() }
        var meta = loadOrCreate(at: path)
        meta.pipelineCancelled = cancelled
        try? save(meta, to: path)
    }

    static func clearSummaryAttempts(at path: String) {
        lock.lock()
        defer { lock.unlock() }
        guard var meta = load(from: path), meta.processing != nil else { return }
        meta.processing?.summaryAttempts = 0
        try? save(meta, to: path)
    }

    @discardableResult
    public static func mutateSpeakers(
        at path: String,
        _ transform: (inout [String: RecordingMetadata.SpeakerMeta]) -> Void
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard var meta = load(from: path) else { return false }
        let before = meta.speakers ?? [:]
        var speakers = before
        transform(&speakers)
        meta.speakers = speakers
        do {
            try save(meta, to: path)
            SpeakerWrites.current?.append(SpeakerWrite(metaPath: path, before: before, after: speakers))
            return true
        } catch {
            return false
        }
    }

    public static func recordingSpeakerWrites(_ work: () -> Void) -> [SpeakerWrite] {
        let writes = SpeakerWrites()
        Thread.current.threadDictionary[SpeakerWrites.key] = writes
        defer { Thread.current.threadDictionary.removeObject(forKey: SpeakerWrites.key) }
        work()
        return writes.list
    }

    public static func appendMicRestart(_ restart: MicRestart, at path: String) {
        lock.lock()
        defer { lock.unlock() }
        guard var meta = load(from: path) else { return }
        meta.micRestarts = (meta.micRestarts ?? []) + [restart]
        try? save(meta, to: path)
    }

    public static func setMicEchoSegmentsDropped(_ count: Int?, at path: String) {
        lock.lock()
        defer { lock.unlock() }
        guard var meta = load(from: path), meta.micEchoSegmentsDropped != count else { return }
        meta.micEchoSegmentsDropped = count
        try? save(meta, to: path)
    }

    public static func setDiarization(_ summary: DiarizationSummary?, at path: String) {
        lock.lock()
        defer { lock.unlock() }
        let slots = summary?.slotsUsed
        let saturated = slots != nil && summary?.saturated == true
        let windows = summary?.windowCount
        guard var meta = load(from: path),
              meta.diarizerSlotsUsed != slots || meta.diarizerSaturated != saturated
                || meta.diarizerWindowCount != windows else { return }
        meta.diarizerSlotsUsed = slots
        meta.diarizerSaturated = saturated
        meta.diarizerWindowCount = windows
        try? save(meta, to: path)
    }

    public static func setCallNames(_ names: [String: String]?, voiceSeconds: [String: Double]? = nil, at path: String) {
        lock.lock()
        defer { lock.unlock() }
        guard var meta = load(from: path), names != nil || meta.speakersFromCall else { return }
        meta.speakersFromCall = names != nil
        var speakers = meta.speakers ?? [:]
        for label in Set(speakers.keys).union((names ?? [:]).keys).union((voiceSeconds ?? [:]).keys) {
            var entry = speakers[label] ?? RecordingMetadata.SpeakerMeta()
            entry.callName = names?[label]
            entry.voiceSeconds = voiceSeconds?[label]
            speakers[label] = entry
        }
        meta.speakers = speakers.isEmpty ? meta.speakers : speakers
        try? save(meta, to: path)
    }

    public static func clearSpeakers(at path: String) {
        lock.lock()
        defer { lock.unlock() }
        var meta = loadOrCreate(at: path)
        meta.speakers = nil
        try? save(meta, to: path)
    }

    public static func setSTTSettings(_ settings: RecordingMetadata.STTSettings, at path: String) {
        lock.lock()
        defer { lock.unlock() }
        var meta = loadOrCreate(at: path)
        meta.stt = settings
        try? save(meta, to: path)
    }

    public static func setSummarySettings(_ settings: RecordingMetadata.SummarySettings, at path: String) {
        lock.lock()
        defer { lock.unlock() }
        var meta = loadOrCreate(at: path)
        meta.summary = settings
        meta.autoSummary = true
        try? save(meta, to: path)
    }

    public static func clearPipelineTitleIfNotUserEdited(at path: String) {
        lock.lock()
        defer { lock.unlock() }
        var meta = loadOrCreate(at: path)
        guard meta.importInfo?.originalTitle == nil else { return }
        meta.generatedTitle = nil
        if !meta.titleEditedByUser { meta.title = nil }
        try? save(meta, to: path)
    }

    @discardableResult
    public static func regenerateTitle(at path: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        var meta = loadOrCreate(at: path)
        guard let generated = meta.importInfo?.originalTitle ?? meta.generatedTitle else { return nil }
        meta.title = generated
        meta.titleEditedByUser = false
        try? save(meta, to: path)
        return generated
    }

    public static func saveSummaryLanguage(_ language: String, to path: String) {
        lock.lock()
        defer { lock.unlock() }
        var meta = loadOrCreate(at: path)
        meta.summaryLanguage = language
        try? save(meta, to: path)
    }

    static func awaitsGeneratedTitle(at path: String) -> Bool {
        load(from: path)?.awaitsGeneratedTitle ?? true
    }

    static func saveGeneratedTitle(_ title: String, to path: String) -> Bool {
        lock.withLock {
            var meta = loadOrCreate(at: path)
            guard !Task.isCancelled, meta.awaitsGeneratedTitle else { return false }
            meta.generatedTitle = title
            meta.title = meta.title ?? title
            try? save(meta, to: path)
            return true
        }
    }

    @discardableResult
    public static func savePipelineTitle(_ title: String, to path: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        var meta = loadOrCreate(at: path)
        guard !meta.titleEditedByUser, meta.importInfo?.originalTitle == nil else { return false }
        meta.title = title
        meta.generatedTitle = title
        try? save(meta, to: path)
        return true
    }
}

public struct SpeakerWrite: Sendable {
    public let metaPath: String
    public let before: [String: RecordingMetadata.SpeakerMeta]
    public let after: [String: RecordingMetadata.SpeakerMeta]
}

// Thread-local so only writes made by the recorded action are captured, not the pipeline's writes on other threads.
private final class SpeakerWrites {
    static let key = "RecordingMetadataStore.speakerWrites"
    static var current: SpeakerWrites? { Thread.current.threadDictionary[key] as? SpeakerWrites }

    private(set) var list: [SpeakerWrite] = []

    func append(_ write: SpeakerWrite) { list.append(write) }
}
