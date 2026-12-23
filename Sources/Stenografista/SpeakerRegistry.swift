import FluidAudio
import Foundation

// MARK: - Protocol

public protocol SpeakerRegistering: AnyObject, Sendable {
    func matchSpeaker(embedding: [Float]) -> (entry: SpeakerEntry, similarity: Float)?
    func addSpeaker(embedding: [Float], label: String?, isHost: Bool) -> UUID
    func addFingerprint(id: UUID, embedding: [Float])
    func addCallName(id: UUID, callName: String)
    func removeCallName(id: UUID, callName: String)
    func clearFingerprints(id: UUID)
    func setLabel(id: UUID, label: String?)
    func setColor(id: UUID, color: String?)
    func removeSpeaker(id: UUID)
    func restoreSpeakers(_ restored: [SpeakerEntry])
    func allSpeakers() -> [SpeakerEntry]
    func speaker(byId id: UUID) -> SpeakerEntry?
    func mergeSpeakers(from sourceId: UUID, into targetId: UUID)
    func flushPendingSaves()
}

// MARK: - Data Model

public struct SpeakerEntry: Sendable, Equatable {
    public let id: UUID
    public var label: String?
    public var fingerprints: [[Float]]
    public var updateCount: Int
    public var lastUpdated: Date
    public var recordingCount: Int
    public var isHost: Bool
    public var modelId: String?
    public var color: String?
    public var callNames: [String]

    public init(
        id: UUID,
        label: String?,
        fingerprints: [[Float]],
        updateCount: Int,
        lastUpdated: Date,
        recordingCount: Int,
        isHost: Bool,
        modelId: String?,
        color: String?,
        callNames: [String] = []
    ) {
        self.id = id
        self.label = label
        self.fingerprints = fingerprints
        self.updateCount = updateCount
        self.lastUpdated = lastUpdated
        self.recordingCount = recordingCount
        self.isHost = isHost
        self.modelId = modelId
        self.color = color
        self.callNames = callNames
    }

    public var centroid: [Float] {
        guard let first = fingerprints.first else { return [] }
        guard fingerprints.count > 1 else { return first }
        var sum = [Float](repeating: 0, count: first.count)
        for fp in fingerprints where fp.count == first.count {
            for i in 0..<sum.count { sum[i] += fp[i] }
        }
        return SpeakerRegistry.l2Normalize(sum)
    }

    public func bestSimilarity(to embedding: [Float]) -> Float? {
        var best: Float?
        for fp in fingerprints {
            let distance = SpeakerUtilities.cosineDistance(fp, embedding)
            guard distance.isFinite else { continue }
            let similarity = 1.0 - distance
            if best == nil || similarity > (best ?? -1) { best = similarity }
        }
        return best
    }
}

// MARK: - Codable (legacy single-embedding format migration)

extension SpeakerEntry: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, label, fingerprints, embedding, updateCount, lastUpdated
        case recordingCount, isHost, modelId, color, callNames
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        if let fps = try c.decodeIfPresent([[Float]].self, forKey: .fingerprints) {
            fingerprints = fps
        } else if let emb = try c.decodeIfPresent([Float].self, forKey: .embedding), !emb.isEmpty {
            fingerprints = [emb]
        } else {
            fingerprints = []
        }
        updateCount = try c.decode(Int.self, forKey: .updateCount)
        lastUpdated = try c.decode(Date.self, forKey: .lastUpdated)
        recordingCount = try c.decode(Int.self, forKey: .recordingCount)
        isHost = try c.decode(Bool.self, forKey: .isHost)
        modelId = try c.decodeIfPresent(String.self, forKey: .modelId)
        color = try c.decodeIfPresent(String.self, forKey: .color)
        callNames = try c.decodeIfPresent([String].self, forKey: .callNames) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(label, forKey: .label)
        try c.encode(fingerprints, forKey: .fingerprints)
        try c.encode(updateCount, forKey: .updateCount)
        try c.encode(lastUpdated, forKey: .lastUpdated)
        try c.encode(recordingCount, forKey: .recordingCount)
        try c.encode(isHost, forKey: .isHost)
        try c.encodeIfPresent(modelId, forKey: .modelId)
        try c.encodeIfPresent(color, forKey: .color)
        if !callNames.isEmpty { try c.encode(callNames, forKey: .callNames) }
    }
}

// MARK: - SpeakerRegistry

public final class SpeakerRegistry: SpeakerRegistering, @unchecked Sendable {
    // MARK: - Constants

    static let matchThreshold: Float = 0.72

    static let migrationAbsorbThreshold: Float = 0.78

    static let maxFingerprints = 20

    static let fingerprintDedupThreshold: Float = 0.99

    static let embeddingDimension = 256

    static let currentModelId = ModelNames.Diarizer.embedding

    // MARK: - Notifications

    public static let didChangeNotification = Notification.Name("SpeakerRegistryDidChange")

    // MARK: - State

    private let lock = NSLock()
    private let saveQueue = DispatchQueue(label: "stenografista.speaker-registry.save", qos: .utility)
    private var entries: [UUID: SpeakerEntry] = [:]
    private let storagePath: String
    private var wasDamaged = false

    // MARK: - Init

    public init(storagePath: String? = nil, hostVoiceprintPath: String? = nil) {
        if let storagePath {
            self.storagePath = storagePath
        } else {
            let appSupportURL = FileManager.default.urls(
                for: .applicationSupportDirectory, in: .userDomainMask
            ).first
            let dir = (appSupportURL?.path ?? NSHomeDirectory() + "/Library/Application Support") + "/Stenografista"
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            self.storagePath = dir + "/speaker_registry.json"
        }

        load()

        let vpPath: String
        if let hostVoiceprintPath {
            vpPath = hostVoiceprintPath
        } else {
            let appSupportURL = FileManager.default.urls(
                for: .applicationSupportDirectory, in: .userDomainMask
            ).first
            vpPath = (appSupportURL?.path ?? NSHomeDirectory() + "/Library/Application Support")
                + "/Stenografista/host_voiceprint.json"
        }

        if lock.withLock({ entries.isEmpty }) {
            migrateHostVoiceprint(from: vpPath)
        } else if wasDamaged, !allSpeakers().contains(where: \.isHost) {
            migrateHostVoiceprint(from: vpPath)
        }
    }

    // MARK: - SpeakerRegistering

    public func matchSpeaker(embedding: [Float]) -> (entry: SpeakerEntry, similarity: Float)? {
        let snapshot = lock.withLock { Array(entries.values) }
        var best: (entry: SpeakerEntry, similarity: Float)?

        for entry in snapshot {
            guard !entry.isHost, entry.modelId == Self.currentModelId else { continue }
            guard let similarity = entry.bestSimilarity(to: embedding),
                  similarity >= Self.matchThreshold else { continue }
            if let current = best {
                if similarity > current.similarity
                    || (similarity == current.similarity
                        && entry.id.uuidString < current.entry.id.uuidString) {
                    best = (entry, similarity)
                }
            } else {
                best = (entry, similarity)
            }
        }

        return best
    }

    @discardableResult
    public func addSpeaker(embedding: [Float], label: String?, isHost: Bool) -> UUID {
        let id = UUID()
        let autoColor: String? = isHost ? nil : nextPaletteColor()
        let fingerprints: [[Float]] = embedding.isEmpty ? [] : [Self.l2Normalize(embedding)]
        let entry = SpeakerEntry(
            id: id,
            label: label,
            fingerprints: fingerprints,
            updateCount: 1,
            lastUpdated: Date(),
            recordingCount: 1,
            isHost: isHost,
            modelId: Self.currentModelId,
            color: autoColor
        )
        lock.withLock { entries[id] = entry }
        save()

        if label != nil {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }

        return id
    }

    public func addFingerprint(id: UUID, embedding: [Float]) {
        guard embedding.count == Self.embeddingDimension else {
            Log.info(
                "addFingerprint: dimension mismatch for \(id): expected \(Self.embeddingDimension), got \(embedding.count) — skipping",
                tag: "SpeakerRegistry"
            )
            return
        }
        let normalized = Self.l2Normalize(embedding)
        var added = false
        lock.withLock {
            guard var entry = entries[id] else { return }
            let isDuplicate = entry.bestSimilarity(to: normalized).map {
                $0 >= Self.fingerprintDedupThreshold
            } ?? false
            entry.recordingCount += 1
            entry.lastUpdated = Date()
            if !isDuplicate {
                entry.fingerprints.append(normalized)
                if entry.fingerprints.count > Self.maxFingerprints {
                    entry.fingerprints.removeFirst(entry.fingerprints.count - Self.maxFingerprints)
                }
                entry.updateCount += 1
                added = true
            }
            entries[id] = entry
        }
        save()
        if added {
            Log.info("Added fingerprint to speaker \(id)", tag: "SpeakerRegistry")
        }
    }

    public func setLabel(id: UUID, label: String?) {
        lock.withLock {
            guard var entry = entries[id] else { return }
            entry.label = label
            entry.lastUpdated = Date()
            entries[id] = entry
        }
        save()
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    public func addCallName(id: UUID, callName: String) {
        let key = Self.callNameKey(callName)
        guard !key.isEmpty else { return }
        let added = lock.withLock { () -> Bool in
            guard var entry = entries[id], !entry.callNames.contains(where: { Self.callNameKey($0) == key }) else { return false }
            entry.callNames.append(callName)
            entries[id] = entry
            return true
        }
        guard added else { return }
        save()
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        Log.info("Linked a call name to speaker \(id)", tag: "SpeakerRegistry")
    }

    public func removeCallName(id: UUID, callName: String) {
        let key = Self.callNameKey(callName)
        let removed = lock.withLock { () -> Bool in
            guard var entry = entries[id], entry.callNames.contains(where: { Self.callNameKey($0) == key }) else { return false }
            entry.callNames.removeAll { Self.callNameKey($0) == key }
            entries[id] = entry
            return true
        }
        guard removed else { return }
        save()
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        Log.info("Removed a call name from speaker \(id)", tag: "SpeakerRegistry")
    }

    public func clearFingerprints(id: UUID) {
        lock.withLock {
            guard var entry = entries[id] else { return }
            entry.fingerprints = []
            entry.updateCount += 1
            entry.lastUpdated = Date()
            entries[id] = entry
        }
        save()
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        Log.info("Cleared voice samples of speaker \(id)", tag: "SpeakerRegistry")
    }

    public static func callNameKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public func setColor(id: UUID, color: String?) {
        lock.withLock {
            guard var entry = entries[id] else { return }
            entry.color = color
            entries[id] = entry
        }
        save()
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    private func nextPaletteColor() -> String {
        let palette = BrandColors.speakerPalette
        let usedColors = lock.withLock {
            Set(entries.values.compactMap { $0.isHost ? nil : $0.color })
        }
        if let unused = palette.first(where: { !usedColors.contains($0) }) {
            return unused
        }
        let nonHostCount = lock.withLock {
            entries.values.filter { !$0.isHost }.count
        }
        return palette[nonHostCount % palette.count]
    }

    public func removeSpeaker(id: UUID) {
        lock.withLock { _ = entries.removeValue(forKey: id) }
        save()
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    public func restoreSpeakers(_ restored: [SpeakerEntry]) {
        guard !restored.isEmpty else { return }
        lock.withLock {
            for entry in restored { entries[entry.id] = entry }
        }
        save()
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    public func mergeSpeakers(from sourceId: UUID, into targetId: UUID) {
        guard sourceId != targetId else {
            Log.info("mergeSpeakers: source == target (\(sourceId)), no-op", tag: "SpeakerRegistry")
            return
        }
        lock.withLock {
            guard var target = entries[targetId], let source = entries[sourceId] else { return }

            for fp in source.fingerprints where target.fingerprints.count < Self.maxFingerprints {
                let isDuplicate = target.bestSimilarity(to: fp).map {
                    $0 >= Self.fingerprintDedupThreshold
                } ?? false
                if !isDuplicate { target.fingerprints.append(fp) }
            }

            target.updateCount += source.updateCount
            target.recordingCount += source.recordingCount
            target.lastUpdated = Date()

            if target.label == nil, let sourceLabel = source.label {
                target.label = sourceLabel
            }
            if target.color == nil, let sourceColor = source.color {
                target.color = sourceColor
            }
            for name in source.callNames
            where !target.callNames.contains(where: { Self.callNameKey($0) == Self.callNameKey(name) }) {
                target.callNames.append(name)
            }

            entries[targetId] = target
            entries.removeValue(forKey: sourceId)
        }
        save()
        Log.info("Merged speaker \(sourceId) into \(targetId)", tag: "SpeakerRegistry")
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    public func allSpeakers() -> [SpeakerEntry] {
        lock.withLock { Array(entries.values) }
    }

    public func speaker(byId id: UUID) -> SpeakerEntry? {
        lock.withLock { entries[id] }
    }

    // MARK: - Meta Rewrite (manual person merge)

    public static func rewriteMetaFiles(replacing oldId: UUID, with newId: UUID, in directory: String) {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(atPath: directory) else { return }
        for case let name as String in enumerator where name.hasSuffix("_meta.yaml") {
            let path = URL(fileURLWithPath: directory).appendingPathComponent(name).path
            guard let meta = RecordingMetadataStore.load(from: path),
                  let speakers = meta.speakers,
                  speakers.values.contains(where: { $0.registryId == oldId }) else { continue }
            let saved = RecordingMetadataStore.mutateSpeakers(at: path) { speakers in
                for (label, speakerMeta) in speakers where speakerMeta.registryId == oldId {
                    var updated = speakerMeta
                    updated.registryId = newId
                    speakers[label] = updated
                }
            }
            guard saved else {
                Log.info("Failed to rewrite \(name)", tag: "SpeakerRegistry")
                continue
            }
            Log.info(
                "Rewrote \(name): replaced registry ID \(oldId) → \(newId)",
                tag: "SpeakerRegistry"
            )
        }
    }

    // MARK: - Persistence

    private func load() {
        guard FileManager.default.fileExists(atPath: storagePath) else { return }
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: storagePath))
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let loaded: [SpeakerEntry]
            do {
                loaded = try decoder.decode([SpeakerEntry].self, from: data)
            } catch {
                UnreadableFile.setAside(storagePath)
                wasDamaged = true
                loaded = Self.readableEntries(in: data, decoder: decoder)
                Log.info("Speaker registry is damaged, read \(loaded.count) entries: \(error)", tag: "SpeakerRegistry")
            }

            var valid: [UUID: SpeakerEntry] = [:]
            for var entry in loaded {
                guard let storedModelId = entry.modelId, storedModelId == Self.currentModelId else {
                    let found = entry.modelId ?? "<none>"
                    Log.info(
                        "Skipping speaker \(entry.id): model mismatch (stored=\(found), current=\(Self.currentModelId))",
                        tag: "SpeakerRegistry"
                    )
                    continue
                }
                entry.fingerprints = entry.fingerprints.filter { $0.count == Self.embeddingDimension }
                guard !entry.fingerprints.isEmpty || entry.label != nil || entry.isHost else {
                    Log.info(
                        "Skipping speaker \(entry.id): no usable fingerprints and no label",
                        tag: "SpeakerRegistry"
                    )
                    continue
                }
                valid[entry.id] = entry
            }

            let migrated = Self.migrateLegacyEntries(&valid)

            let palette = BrandColors.speakerPalette
            let usedColors = Set(valid.values.compactMap { $0.isHost ? nil : $0.color })
            var needsSave = migrated
            for (id, entry) in valid where !entry.isHost && entry.color == nil {
                let color = palette.first { !usedColors.contains($0) }
                    ?? palette[valid.values.filter({ !$0.isHost }).count % palette.count]
                var updated = entry
                updated.color = color
                valid[id] = updated
                needsSave = true
            }

            lock.withLock { entries = valid }
            if needsSave { save() }
            Log.info("Loaded \(valid.count) speakers from registry", tag: "SpeakerRegistry")
        } catch {
            UnreadableFile.setAside(storagePath)
            Log.info("Failed to load speaker registry: \(error)", tag: "SpeakerRegistry")
        }
    }

    private static func readableEntries(in data: Data, decoder: JSONDecoder) -> [SpeakerEntry] {
        let entryStart = Data("\n  {".utf8), entryEnd = Data("\n  }".utf8), firstFieldBehindTheSamples = Data("\n    \"id\"".utf8)
        var people: [SpeakerEntry] = []
        var rest = data
        while let end = rest.range(of: entryEnd)?.upperBound {
            let part = rest[..<end]
            rest = rest[end...]
            if let start = part.range(of: entryStart, options: .backwards)?.lowerBound,
               let whole = try? decoder.decode(SpeakerEntry.self, from: part[start...]) {
                people.append(whole)
            } else if let id = part.range(of: firstFieldBehindTheSamples, options: .backwards)?.lowerBound,
                      let withoutSamples = try? decoder.decode(SpeakerEntry.self, from: Data("{".utf8) + part[id...]), !withoutSamples.isHost {
                people.append(withoutSamples)
            }
        }
        return people
    }

    private static func migrateLegacyEntries(_ valid: inout [UUID: SpeakerEntry]) -> Bool {
        let unlabeled = valid.values.filter { !$0.isHost && $0.label == nil }
        guard !unlabeled.isEmpty else { return false }

        var absorbed = 0
        for twin in unlabeled.sorted(by: { $0.recordingCount > $1.recordingCount }) {
            let twinPrint = twin.centroid
            guard !twinPrint.isEmpty else {
                valid.removeValue(forKey: twin.id)
                continue
            }
            var best: (id: UUID, similarity: Float)?
            for person in valid.values where !person.isHost && person.label != nil {
                guard let sim = person.bestSimilarity(to: twinPrint) else { continue }
                if let current = best {
                    if sim > current.similarity
                        || (sim == current.similarity
                            && person.id.uuidString < current.id.uuidString) {
                        best = (person.id, sim)
                    }
                } else {
                    best = (person.id, sim)
                }
            }
            if let best, best.similarity >= migrationAbsorbThreshold, var person = valid[best.id] {
                let isDuplicate = person.bestSimilarity(to: twinPrint).map {
                    $0 >= fingerprintDedupThreshold
                } ?? false
                if !isDuplicate, person.fingerprints.count < maxFingerprints {
                    person.fingerprints.append(twinPrint)
                }
                person.recordingCount += twin.recordingCount
                valid[best.id] = person
                absorbed += 1
                Log.info(
                    "Migration: absorbed unlabeled twin \(twin.id) into \(best.id) (similarity=\(best.similarity))",
                    tag: "SpeakerRegistry"
                )
            }
            valid.removeValue(forKey: twin.id)
        }

        Log.info(
            "Migration: \(unlabeled.count) unlabeled entries, \(absorbed) absorbed into named persons, rest dropped",
            tag: "SpeakerRegistry"
        )
        return true
    }

    private func save() {
        saveQueue.async { [self] in
            let snapshot = lock.withLock { Array(entries.values) }
            do {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
                let data = try encoder.encode(snapshot)
                try data.write(to: URL(fileURLWithPath: storagePath), options: .atomic)
            } catch {
                Log.info("Failed to save speaker registry: \(error)", tag: "SpeakerRegistry")
            }
        }
    }

    public func flushPendingSaves() {
        saveQueue.sync { /* no-op */ }
    }

    // MARK: - Migration

    private func migrateHostVoiceprint(from path: String) {
        guard FileManager.default.fileExists(atPath: path) else { return }
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let stored = try decoder.decode(StoredVoiceprint.self, from: data)

            guard let storedModelId = stored.modelId, storedModelId == Self.currentModelId else {
                Log.info("Skipping host voiceprint migration: model mismatch", tag: "SpeakerRegistry")
                return
            }
            guard stored.embedding.count == Self.embeddingDimension else {
                Log.info("Skipping host voiceprint migration: wrong dimension", tag: "SpeakerRegistry")
                return
            }

            let id = UUID()
            let entry = SpeakerEntry(
                id: id,
                label: nil,
                fingerprints: [Self.l2Normalize(stored.embedding)],
                updateCount: stored.updateCount,
                lastUpdated: stored.lastUpdated,
                recordingCount: stored.updateCount,
                isHost: true,
                modelId: storedModelId,
                color: nil
            )
            lock.withLock { entries[id] = entry }
            save()
            Log.info("Migrated host voiceprint to speaker registry (\(stored.updateCount) recordings)", tag: "SpeakerRegistry")
        } catch {
            Log.info("Failed to migrate host voiceprint: \(error)", tag: "SpeakerRegistry")
        }
    }

    // MARK: - Math Utilities

    static func l2Norm(_ v: [Float]) -> Float {
        var sum: Float = 0
        for x in v { sum += x * x }
        return sqrt(sum)
    }

    static func l2Normalize(_ v: [Float]) -> [Float] {
        let norm = l2Norm(v)
        guard norm > 1e-10 else { return v }
        return v.map { $0 / norm }
    }
}

// MARK: - Migration Codable

private struct StoredVoiceprint: Codable {
    var embedding: [Float]
    var updateCount: Int
    var lastUpdated: Date
    var modelId: String?
}
