import Foundation
import GigaAM

public final class GigaAMMLXSpeechRecognizer: SpeechRecognizer, @unchecked Sendable {
    public static let defaultModel: GigaAMModel = .v4RNNT

    private let maxChunkSeconds = 30.0
    private let modelSampleRate = 16000

    private let gigaAMModel: GigaAMModel
    private let store: ModelStore
    private let retireLegacyCache: () -> Void
    private var transcriber: GigaAM.Transcriber?
    private let lock = NSLock()

    public var onChunkProgress: (@Sendable (Int, Int) -> Void)?

    public init(
        model: GigaAMModel = GigaAMMLXSpeechRecognizer.defaultModel,
        store: ModelStore = .default,
        retireLegacyCache: (() -> Void)? = nil
    ) {
        self.gigaAMModel = model
        self.store = store
        self.retireLegacyCache = retireLegacyCache ?? { ModelMaintenance.deleteLegacyGigaAMCache() }
    }

    public func loadModels() async throws {
        MLXMemoryLimits.apply()
        let model = gigaAMModel
        let store = store
        let unreadable = InvalidModelCount()
        let loaded = try await ModelLoadCoordinator.run("gigaam-asr", isRetryable: Self.isRetryable) { heartbeat in
            try await Self.mapCancellation {
                if !store.isDownloaded(model) {
                    let tracker = ProgressTracker()
                    try await store.download(model) { progress in
                        heartbeat()
                        let pct = (Int(progress.fractionCompleted * 100) / 10) * 10
                        if pct != tracker.lastPct {
                            tracker.lastPct = pct
                            Log.info("Fetching GigaAM \(model): \(pct)%", tag: "GigaAM-MLX")
                        }
                    }
                }
                heartbeat()
                do {
                    return try await GigaAM.Transcriber(model: model, store: store)
                } catch let error as GigaAMError where error.code == .invalidModel {
                    // A read can fail transiently under memory pressure; a model that fails twice is damaged,
                    // for example by a cache cleaner, and the next attempt downloads it again.
                    unreadable.count += 1
                    if unreadable.count > 1 {
                        try store.remove(model)
                    }
                    throw error
                }
            }
        }
        lock.withLock { transcriber = loaded }
        Log.info("GigaAM \(model) loaded from \(store.directory.path)", tag: "GigaAM-MLX")
        retireLegacyCache()
    }

    public func transcribe(_ samples: [Float], sampleRate: Int) async throws -> [TranscriptionWord] {
        let loaded: GigaAM.Transcriber = try lock.withLock {
            guard let t = transcriber else { throw GigaAMMLXError.modelsNotLoaded }
            return t
        }
        guard sampleRate == modelSampleRate else {
            throw GigaAMMLXError.unsupportedSampleRate(sampleRate)
        }

        let chunkSamples = Int(maxChunkSeconds * Double(modelSampleRate))
        let totalChunks = max(1, (samples.count + chunkSamples - 1) / chunkSamples)
        var words = [TranscriptionWord]()
        var offset = 0
        var chunkIndex = 0

        while offset < samples.count {
            try Task.checkCancellation()
            let end = min(offset + chunkSamples, samples.count)
            guard end - offset >= 320 else {
                Log.info("Skipping final chunk shorter than 20 ms", tag: "GigaAM-MLX")
                break
            }
            let chunk = Array(samples[offset..<end])
            let chunkOffset = Double(offset) / Double(modelSampleRate)
            onChunkProgress?(chunkIndex + 1, totalChunks)

            let start = CFAbsoluteTimeGetCurrent()
            let transcript = try await Self.mapCancellation {
                // v4 merges and drops words when a 30 s window holds several utterances; split it at pauses.
                try await loaded.transcribe(
                    samples: chunk, sampleRate: Double(self.modelSampleRate), segmentation: .voiceActivity()
                )
            }
            let elapsed = CFAbsoluteTimeGetCurrent() - start
            let chunkDur = Double(chunk.count) / Double(modelSampleRate)
            Log.info(
                "Chunk \(chunkIndex + 1)/\(totalChunks): \(String(format: "%.1f", chunkDur))s in "
                    + "\(String(format: "%.2f", elapsed))s (\(String(format: "%.1f", chunkDur / max(elapsed, 0.001)))x RT)",
                tag: "GigaAM-MLX"
            )

            words.append(contentsOf: transcript.words.map { w in
                TranscriptionWord(
                    text: w.text,
                    startTime: (chunkOffset + w.start).rounded3(),
                    endTime: (chunkOffset + w.end).rounded3()
                )
            })

            offset = end
            chunkIndex += 1
        }

        Log.info("GigaAM MLX decoded \(chunkIndex) chunk(s), \(words.count) words", tag: "GigaAM-MLX")
        return words
    }

    public func unloadModels() {
        lock.withLock { transcriber = nil }
    }

    /// Disk and checksum failures repeat on every attempt, and each attempt would download the model from zero.
    static func isRetryable(_ error: Error) -> Bool {
        guard let error = error as? GigaAMError else { return true }
        return error.code != .storageFailed && error.code != .checksumMismatch
    }

    /// The library reports cancellation as a `GigaAMError`; callers here test for `CancellationError`.
    static func mapCancellation<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as GigaAMError where error.code == .cancelled {
            throw CancellationError()
        }
    }
}

private final class InvalidModelCount: @unchecked Sendable {
    var count = 0
}

public enum GigaAMMLXError: Error, CustomStringConvertible {
    case modelsNotLoaded
    case unsupportedSampleRate(Int)

    public var description: String {
        switch self {
        case .modelsNotLoaded:
            return "GigaAM models not loaded. Call loadModels() first."
        case .unsupportedSampleRate(let rate):
            return "GigaAM requires 16kHz audio, got \(rate)Hz."
        }
    }
}
