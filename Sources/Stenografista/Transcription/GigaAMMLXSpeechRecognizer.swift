import Foundation
import GigaAMKit

public final class GigaAMMLXSpeechRecognizer: SpeechRecognizer, @unchecked Sendable {
    private let maxChunkSeconds = 30.0
    private let modelSampleRate = 16000

    private var model: GigaAMProModel?
    private let lock = NSLock()

    public var onChunkProgress: (@Sendable (Int, Int) -> Void)?

    public init() { /* no-op */ }

    public func loadModels() async throws {
        MLXMemoryLimits.apply()
        let tracker = ProgressTracker()
        let directory = try await ModelLoadCoordinator.run("gigaam-asr") { heartbeat in
            try await HubModelStore.directory(
                for: HubModelPins.gigaAMv3, downloadBase: MLXSummarizer.modelCacheBase
            ) { progress in
                heartbeat()
                let pct = (Int(progress.fractionCompleted * 100) / 10) * 10
                if pct != tracker.lastPct {
                    tracker.lastPct = pct
                    Log.info("Fetching \(HubModelPins.gigaAMv3.repoId): \(pct)%", tag: "GigaAM-MLX")
                }
            }
        }
        let bundle = try ModelBundle.load(
            configuration: GigaAMConfiguration(modelDirectory: directory)
        )
        let loaded = try GigaAMProModel(bundle: bundle)
        lock.withLock { model = loaded }
        Log.info("GigaAM MLX model loaded from \(directory.path)", tag: "GigaAM-MLX")
    }

    // swiftlint:disable:next async_without_await - async signature required by SpeechRecognizer protocol; MLX inference is synchronous
    public func transcribe(_ samples: [Float], sampleRate: Int) async throws -> [TranscriptionWord] {
        let loaded: GigaAMProModel = try lock.withLock {
            guard let m = model else { throw GigaAMMLXError.modelsNotLoaded }
            return m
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
            let end = min(offset + chunkSamples, samples.count)
            guard end - offset >= 320 else {
                Log.info("Skipping final chunk shorter than 20 ms", tag: "GigaAM-MLX")
                break
            }
            let chunk = Array(samples[offset..<end])
            let chunkOffset = Double(offset) / Double(modelSampleRate)
            onChunkProgress?(chunkIndex + 1, totalChunks)

            let start = CFAbsoluteTimeGetCurrent()
            let transcription = try loaded.transcribe(samples: chunk, sampleRate: modelSampleRate)
            let elapsed = CFAbsoluteTimeGetCurrent() - start
            let chunkDur = Double(chunk.count) / Double(modelSampleRate)
            Log.info(
                "Chunk \(chunkIndex + 1)/\(totalChunks): \(String(format: "%.1f", chunkDur))s in "
                    + "\(String(format: "%.2f", elapsed))s (\(String(format: "%.1f", chunkDur / max(elapsed, 0.001)))x RT)",
                tag: "GigaAM-MLX"
            )

            words.append(contentsOf: transcription.words.map { w in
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
        lock.withLock { model = nil }
    }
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
