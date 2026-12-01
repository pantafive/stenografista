import CoreML
import FluidAudio
import Foundation

public final class NemotronSpeakerDiarizer: SpeakerDiarizer, @unchecked Sendable {
    public enum Mode: String, Sendable {
        case streaming
        case complete
    }

    public typealias Inference = @Sendable (_ samples: [Float], _ mode: Mode) throws -> (probabilities: [Float], frameCount: Int)

    public static let modelConfig = Nemotron3Config.offline
    public static let computeUnits: MLComputeUnits = .cpuAndGPU
    public static let modelRevision = FluidModelRevisions.nemotronDiarizer
    public static let activityThreshold: Float = 0.5
    public static let minSegmentSeconds: Float = 0.2
    public static let frameSeconds: Float = 0.01
    public static let slotCount = modelConfig.numSpeakers
    public static let streamPieceSamples = modelConfig.chunkLen * modelConfig.subsamplingFactor * (modelConfig.sampleRate / 100)

    private let mode: Mode
    private let load: @Sendable () async throws -> Inference
    private let lock = NSLock()
    private var inference: Inference?
    private let queue = DispatchQueue(label: "dev.pantafive.stenografista.nemotron-diarizer", qos: .userInitiated)

    @preconcurrency
    public init(mode: Mode = .streaming, load: @escaping @Sendable () async throws -> Inference = NemotronSpeakerDiarizer.loadFromHub) {
        self.mode = mode
        self.load = load
    }

    public func loadModels() async throws {
        let loaded = try await load()
        lock.withLock { inference = loaded }
    }

    public func unloadModels() {
        lock.withLock { inference = nil }
    }

    public func diarize(_ samples: [Float], sampleRate: Int) async throws -> [DiarizationSegment] {
        guard sampleRate == Self.modelConfig.sampleRate else {
            throw NemotronSpeakerDiarizerError.unsupportedSampleRate(sampleRate)
        }
        let run = try await currentInference()
        let mode = self.mode
        let output = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try run(samples, mode) })
            }
        }
        let segments = Self.segments(probabilities: output.probabilities, frameCount: output.frameCount)
        let used = Self.slotsUsed(segments)
        Log.info("Nemotron: \(segments.count) segments in \(used)/\(Self.slotCount) slots (\(mode.rawValue))",
                 tag: "Diarizer")
        return segments
    }

    public var maxSpeakers: Int? { Self.slotCount }

    private func currentInference() async throws -> Inference {
        if let loaded = lock.withLock({ inference }) { return loaded }
        let loaded = try await load()
        lock.withLock { inference = loaded }
        return loaded
    }

    // MARK: - Pure rules

    public static func segments(probabilities: [Float], frameCount: Int) -> [DiarizationSegment] {
        Nemotron3Diarizer.segments(
            probabilities: probabilities, frameCount: frameCount, numSpeakers: slotCount,
            threshold: activityThreshold, frameSeconds: frameSeconds, minDurationSeconds: minSegmentSeconds
        ).map {
            DiarizationSegment(speakerId: speakerId(slot: $0.speakerIndex),
                               startTime: Double($0.startSeconds), endTime: Double($0.endSeconds))
        }
    }

    public static func speakerId(slot: Int) -> String { String(format: "SPEAKER_%02d", slot) }

    public static func slotsUsed(_ segments: [DiarizationSegment]) -> Int { Set(segments.map(\.speakerId)).count }

    public static func isSaturated(slotsUsed: Int) -> Bool { slotsUsed >= slotCount }

    // MARK: - Model

    @Sendable
    public static func loadFromHub() async throws -> Inference {
        FluidModelRevisions.apply()
        let models = try await ModelLoadCoordinator.run("diarizer-nemotron3") { heartbeat in
            ModelBox(try await Nemotron3Models.loadFromHuggingFace(
                config: modelConfig, computeUnits: computeUnits, progressHandler: { _ in heartbeat() }
            ))
        }
        let engine = Engine(Nemotron3Diarizer(config: modelConfig, models: models.value))
        return { samples, mode in try engine.run(samples, mode: mode) }
    }

    private struct ModelBox: @unchecked Sendable {
        let value: Nemotron3Models
        init(_ value: Nemotron3Models) { self.value = value }
    }

    private final class Engine: @unchecked Sendable {
        private let diarizer: Nemotron3Diarizer
        init(_ diarizer: Nemotron3Diarizer) { self.diarizer = diarizer }

        func run(_ samples: [Float], mode: Mode) throws -> (probabilities: [Float], frameCount: Int) {
            switch mode {
            case .complete:
                return try diarizer.processComplete(samples, speechMask: nil)
            case .streaming:
                diarizer.reset()
                var probabilities: [Float] = []
                var frames = 0
                func take(_ results: [Nemotron3ChunkResult]) {
                    for r in results {
                        probabilities.append(contentsOf: r.probabilities)
                        frames += r.frameCount
                    }
                }
                var offset = 0
                while offset < samples.count {
                    let end = min(offset + streamPieceSamples, samples.count)
                    diarizer.appendAudio(Array(samples[offset..<end]))
                    take(try diarizer.processBufferedAudio())
                    offset = end
                }
                take(try diarizer.finishStream())
                return (probabilities, frames)
            }
        }
    }
}

public enum NemotronSpeakerDiarizerError: Error, CustomStringConvertible {
    case unsupportedSampleRate(Int)

    public var description: String {
        switch self {
        case .unsupportedSampleRate(let rate):
            return "Nemotron diarizer needs 16 kHz audio, got \(rate) Hz."
        }
    }
}
