import Foundation

public struct ReversibleChange: Codable, Sendable {
    public struct PersonChange: Codable, Sendable {
        public let id: UUID
        public let before: SpeakerEntry?
        public let after: SpeakerEntry?
    }

    public struct LabelState: Codable, Equatable, Sendable {
        public let exists: Bool
        public let registryId: UUID?
        public let noAuto: Bool
        public let callName: String?
        public let voiceSeconds: Double?
        public let embedding: [Float]?

        init(_ meta: RecordingMetadata.SpeakerMeta?) {
            exists = meta != nil
            registryId = meta?.registryId
            noAuto = meta?.noAuto ?? false
            callName = meta?.callName
            voiceSeconds = meta?.voiceSeconds
            embedding = meta?.embedding
        }

        var meta: RecordingMetadata.SpeakerMeta? {
            guard exists else { return nil }
            return .init(registryId: registryId, embedding: embedding, noAuto: noAuto, callName: callName, voiceSeconds: voiceSeconds)
        }
    }

    public struct LabelChange: Codable, Sendable {
        public let metaPath: String
        public let label: String
        public let before: LabelState
        public var after: LabelState
    }

    public struct TrashedFile: Codable, Sendable {
        public let original: String
        public let trashed: String
    }

    public struct FileChange: Codable, Sendable {
        public let path: String
        public let before: Data?
        public var after: Data?
    }

    public var actionName = ""
    public var title = ""
    public var persons: [PersonChange] = []
    public var labels: [LabelChange] = []
    public var trashed: [TrashedFile] = []
    public var files: [FileChange] = []
    public var staleSummaries: [String] = []

    public init() { /* empty change; record(registry:_:) fills it */ }

    public var isEmpty: Bool {
        persons.isEmpty && labels.isEmpty && trashed.isEmpty && files.isEmpty
    }

    public mutating func keepFiles(_ paths: [String]) {
        files += paths.map { FileChange(path: $0, before: FileManager.default.contents(atPath: $0), after: nil) }
    }

    public mutating func moveToTrash(_ paths: [String]) {
        for path in paths where FileManager.default.fileExists(atPath: path) {
            // swiftlint:disable:next legacy_objc_type - trashItem(at:resultingItemURL:) only accepts an NSURL out-parameter.
            var trashedURL: NSURL?
            do {
                try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &trashedURL)
                if let trashedPath = trashedURL?.path { trashed.append(TrashedFile(original: path, trashed: trashedPath)) }
            } catch {
                Log.info("Could not move \(URL(fileURLWithPath: path).lastPathComponent) to the Trash: \(error)", tag: "Changes")
            }
        }
    }

    mutating func deleteRecording(_ mergedPath: String, pipeline: PostRecordingPipelining?) {
        RecordingFiles.delete(mergedPath) {
            RecordingMetadataStore.clearSummaryAttempts(at: PathUtils.metaPath(for: mergedPath))
            moveToTrash($0)
        }
        pipeline?.forgetRecording(mergedPath: mergedPath)
    }

    public static func record(registry: SpeakerRegistering?, _ work: (inout Self) -> Void) -> Self {
        var change = Self()
        let personsBefore = people(registry)
        let writes = RecordingMetadataStore.recordingSpeakerWrites { work(&change) }
        registry?.flushPendingSaves()
        let personsAfter = people(registry)
        change.persons = Set(personsBefore.keys).union(personsAfter.keys)
            .filter { personsBefore[$0] != personsAfter[$0] }
            .sorted { $0.uuidString < $1.uuidString }
            .map { PersonChange(id: $0, before: personsBefore[$0], after: personsAfter[$0]) }
        change.labels = labelChanges(writes)
        for index in change.files.indices {
            change.files[index].after = FileManager.default.contents(atPath: change.files[index].path)
        }
        change.files.removeAll { $0.before == $0.after }
        return change
    }

    private static func people(_ registry: SpeakerRegistering?) -> [UUID: SpeakerEntry] {
        Dictionary((registry?.allSpeakers() ?? []).map { ($0.id, $0) }) { first, _ in first }
    }

    private static func labelChanges(_ writes: [SpeakerWrite]) -> [LabelChange] {
        var changes: [String: LabelChange] = [:]
        var order: [String] = []
        for write in writes {
            for label in Set(write.before.keys).union(write.after.keys) {
                let key = write.metaPath + "\u{0}" + label
                let after = LabelState(write.after[label])
                if changes[key] != nil {
                    changes[key]?.after = after
                    continue
                }
                changes[key] = LabelChange(metaPath: write.metaPath, label: label, before: LabelState(write.before[label]), after: after)
                order.append(key)
            }
        }
        return order.compactMap { changes[$0] }.filter { $0.before != $0.after }
    }

    // Each part is restored only while it still looks as this change left it, so a late undo never overwrites later edits.
    public func revert(registry: SpeakerRegistering?) -> [String] {
        var unrestored = RecordingFiles.lock.withLock(restoreTrashed)
        for person in persons {
            guard registry?.speaker(byId: person.id) == person.after else {
                unrestored.append("person " + (person.before?.label ?? person.after?.label ?? person.id.uuidString))
                continue
            }
            if let before = person.before {
                registry?.restoreSpeakers([before])
            } else {
                registry?.removeSpeaker(id: person.id)
            }
        }
        registry?.flushPendingSaves()
        for (metaPath, changes) in Dictionary(grouping: labels, by: \.metaPath) {
            RecordingMetadataStore.mutateSpeakers(at: metaPath) { speakers in
                for change in changes where LabelState(speakers[change.label]) == change.after {
                    speakers[change.label] = change.before.meta
                }
            }
        }
        unrestored += restoreFiles()
        for mergedPath in staleSummaries {
            try? FileManager.default.removeItem(atPath: PathUtils.summaryPath(for: mergedPath))
        }
        return unrestored
    }

    private func restoreTrashed() -> [String] {
        var unrestored: [String] = []
        for file in trashed where !FileManager.default.fileExists(atPath: file.original) {
            do {
                try FileManager.default.moveItem(atPath: file.trashed, toPath: file.original)
            } catch {
                unrestored.append(URL(fileURLWithPath: file.original).lastPathComponent)
            }
        }
        return unrestored
    }

    private func restoreFiles() -> [String] {
        var unrestored: [String] = []
        for file in files {
            guard FileManager.default.contents(atPath: file.path) == file.after else {
                unrestored.append(URL(fileURLWithPath: file.path).lastPathComponent)
                continue
            }
            do {
                if let contents = file.before {
                    try contents.write(to: URL(fileURLWithPath: file.path), options: .atomic)
                } else {
                    try FileManager.default.removeItem(atPath: file.path)
                }
            } catch {
                unrestored.append(URL(fileURLWithPath: file.path).lastPathComponent)
            }
        }
        return unrestored
    }
}

public struct ChangeJournal: Sendable {
    public enum Event: String, Codable, Sendable { case done, undone }

    private struct Line: Encodable {
        let time: Date
        let event: Event
        let source: String
        let change: ReversibleChange
        let unrestored: [String]?
    }

    static let maxBytes = 20 * 1024 * 1024
    private static let lock = NSLock()

    public let path: String

    public init(directory: String) {
        path = URL(fileURLWithPath: directory).appendingPathComponent("change_journal.jsonl").path
    }

    public func append(_ event: Event, _ change: ReversibleChange, source: String, unrestored: [String] = [], at time: Date = Date()) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard var data = try? encoder.encode(Line(time: time, event: event, source: source, change: change,
                                                  unrestored: unrestored.isEmpty ? nil : unrestored)) else { return }
        data.append(0x0A)
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: path))?[.size] as? Int, size > Self.maxBytes {
            try? fm.removeItem(atPath: path + ".1")
            try? fm.moveItem(atPath: path, toPath: path + ".1")
        }
        if !fm.fileExists(atPath: path) { fm.createFile(atPath: path, contents: nil) }
        if let handle = FileHandle(forWritingAtPath: path) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        }
        Log.info(
            "Change \(event.rawValue) from \(source): \(change.persons.count) people, "
                + "\(change.labels.count) voice labels, \(change.trashed.count) files trashed, \(change.files.count) files rewritten, "
                + "\(unrestored.count) not restored; before-state in \(path)",
            tag: "Changes"
        )
    }
}
