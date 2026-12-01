import FluidAudio
import Foundation

public final class HostVoiceprintManager: @unchecked Sendable {
    // MARK: - Storage Types

    struct StoredVoiceprint: Codable {
        var embedding: [Float]
        var updateCount: Int
        var lastUpdated: Date
        var modelId: String?
    }

    // MARK: - State

    private let lock = NSLock()
    private var embedding: [Float]?
    private var _updateCount: Int = 0
    private let storagePath: String

    private let emaAlpha: Float = 0.3

    static let embeddingDimension = 256

    public static let maxEmbeddingSamples = 160_000

    static let currentModelId = ModelNames.Diarizer.embedding

    // MARK: - Init

    public init(storagePath: String? = nil) {
        if let storagePath {
            self.storagePath = storagePath
        } else {
            let appSupportURL = FileManager.default.urls(
                for: .applicationSupportDirectory, in: .userDomainMask
            ).first
            let dir = (appSupportURL?.path ?? NSHomeDirectory() + "/Library/Application Support") + "/Stenografista"
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            self.storagePath = dir + "/host_voiceprint.json"
        }
        load()
    }

    // MARK: - Public API

    public func extractEmbedding(from samples: [Float]) async throws -> [Float] {
        let samples = Array(samples.prefix(Self.maxEmbeddingSamples))
        guard samples.count >= 16000 else {
            throw HostVoiceprintError.audioTooShort
        }

        let models = try await DiarizerModels.load()
        let manager = DiarizerManager()
        manager.initialize(models: models)

        let embedding = try manager.extractSpeakerEmbedding(from: samples)

        guard embedding.count == Self.embeddingDimension else {
            throw HostVoiceprintError.invalidEmbedding(
                "Expected \(Self.embeddingDimension) dimensions, got \(embedding.count)"
            )
        }

        let magnitude = Self.l2Norm(embedding)
        guard magnitude > 1e-6 else {
            throw HostVoiceprintError.invalidEmbedding("Zero-magnitude embedding")
        }

        manager.cleanup()
        return embedding
    }

    public func updateVoiceprint(with newEmbedding: [Float]) {
        lock.withLock {
            if let existing = embedding {
                guard newEmbedding.count == existing.count else {
                    Log.info(
                        "Voiceprint dimension mismatch: stored=\(existing.count), new=\(newEmbedding.count) — skipping update",
                        tag: "Voiceprint"
                    )
                    return
                }
                var blended = [Float](repeating: 0, count: existing.count)
                let oneMinusAlpha = 1.0 - emaAlpha
                for i in 0..<existing.count {
                    blended[i] = oneMinusAlpha * existing[i] + emaAlpha * newEmbedding[i]
                }
                embedding = Self.l2Normalize(blended)
            } else {
                embedding = Self.l2Normalize(newEmbedding)
            }
            _updateCount += 1
        }
        save()
    }

    public var currentVoiceprint: [Float]? {
        lock.withLock { embedding }
    }

    public var recordingCount: Int {
        lock.withLock { _updateCount }
    }

    public func similarity(to other: [Float]) -> Float? {
        guard let stored = lock.withLock({ embedding }) else { return nil }
        let distance = SpeakerUtilities.cosineDistance(stored, other)
        guard distance.isFinite else { return nil }
        return 1.0 - distance
    }

    // MARK: - Persistence

    public func load() {
        guard FileManager.default.fileExists(atPath: storagePath) else { return }
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: storagePath))
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let stored = try decoder.decode(StoredVoiceprint.self, from: data)
            guard let storedModelId = stored.modelId, storedModelId == Self.currentModelId else {
                let found = stored.modelId ?? "<none>"
                Log.info(
                    "Discarding stored voiceprint: model mismatch (stored=\(found), current=\(Self.currentModelId))",
                    tag: "Voiceprint"
                )
                try? FileManager.default.removeItem(atPath: storagePath)
                return
            }
            guard stored.embedding.count == Self.embeddingDimension else {
                Log.info("Ignoring stored voiceprint with wrong dimension: \(stored.embedding.count)", tag: "Voiceprint")
                return
            }
            lock.withLock {
                embedding = stored.embedding
                _updateCount = stored.updateCount
            }
            Log.info("Loaded host voiceprint (\(stored.updateCount) recordings, model=\(storedModelId))", tag: "Voiceprint")
        } catch {
            Log.info("Failed to load host voiceprint: \(error)", tag: "Voiceprint")
        }
    }

    private func save() {
        let (emb, count) = lock.withLock { (embedding, _updateCount) }
        guard let emb else { return }

        let stored = StoredVoiceprint(
            embedding: emb,
            updateCount: count,
            lastUpdated: Date(),
            modelId: Self.currentModelId
        )
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(stored)
            try data.write(to: URL(fileURLWithPath: storagePath), options: .atomic)
            Log.info("Saved host voiceprint (recording #\(count))", tag: "Voiceprint")
        } catch {
            Log.info("Failed to save host voiceprint: \(error)", tag: "Voiceprint")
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

// MARK: - Errors

public enum HostVoiceprintError: Error, CustomStringConvertible {
    case audioTooShort
    case invalidEmbedding(String)

    public var description: String {
        switch self {
        case .audioTooShort:
            return "Audio too short for voiceprint extraction (minimum 1 second at 16kHz)"
        case .invalidEmbedding(let reason):
            return "Invalid speaker embedding: \(reason)"
        }
    }
}
