import Foundation

// MARK: - Speech Recognition

public protocol SpeechRecognizer: Sendable {
    func loadModels() async throws

    func transcribe(_ samples: [Float], sampleRate: Int) async throws -> [TranscriptionWord]

    /// `speechRanges` are the stretches of `samples`, in seconds, that the app's voice activity detection found.
    func transcribe(
        _ samples: [Float], sampleRate: Int, speechRanges: [Range<TimeInterval>]?
    ) async throws -> [TranscriptionWord]

    func unloadModels()
}

public extension SpeechRecognizer {
    func transcribe(
        _ samples: [Float], sampleRate: Int, speechRanges _: [Range<TimeInterval>]?
    ) async throws -> [TranscriptionWord] {
        try await transcribe(samples, sampleRate: sampleRate)
    }
}

// MARK: - Speaker Diarization

public protocol SpeakerDiarizer: Sendable {
    func loadModels() async throws

    func diarize(_ samples: [Float], sampleRate: Int) async throws -> [DiarizationSegment]

    func unloadModels()

    var maxSpeakers: Int? { get }
}

public extension SpeakerDiarizer {
    var maxSpeakers: Int? { nil }
}

public struct DiarizationSummary: Codable, Sendable, Equatable {
    public let slotsUsed: Int?
    public let slotCount: Int?
    public let failure: String?
    public let windowCount: Int?

    public init(slotsUsed: Int?, slotCount: Int?, failure: String? = nil, windowCount: Int? = nil) {
        self.slotsUsed = slotsUsed
        self.slotCount = slotCount
        self.failure = failure
        self.windowCount = windowCount
    }

    public var saturated: Bool {
        guard let slotsUsed, let slotCount else { return false }
        return slotsUsed >= slotCount
    }
}

public enum DiarizationStep {
    public static func run(
        _ diarizer: SpeakerDiarizer, samples: [Float], sampleRate: Int, tag: String
    ) async throws -> (segments: [DiarizationSegment], summary: DiarizationSummary) {
        do {
            let segments = try await diarizer.diarize(samples, sampleRate: sampleRate)
            try Task.checkCancellation()
            let summary = DiarizationSummary(
                slotsUsed: Set(segments.map(\.speakerId)).count, slotCount: diarizer.maxSpeakers
            )
            if summary.saturated {
                Log.info("Diarization used all \(summary.slotCount ?? 0) speaker slots — labels may mix voices",
                         tag: tag)
                if let recovered = try await WindowedDiarization.recover(
                    diarizer, samples: samples, sampleRate: sampleRate, tag: tag
                ) {
                    return recovered
                }
            }
            return (segments, summary)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            Log.info("Diarization failed, remote speakers stay Unknown: \(error)", tag: tag)
            return ([], DiarizationSummary(slotsUsed: nil, slotCount: diarizer.maxSpeakers, failure: "\(error)"))
        }
    }
}

// MARK: - Track Extraction

public protocol TrackExtracting: Sendable {
    func audioTrackCount(from path: String) async throws -> Int

    func extractTrack(at trackIndex: Int, from path: String, targetSampleRate: Float64) async throws -> [Float]
}

// MARK: - Transcription Pipeline

public protocol TranscriptionPipeline: Sendable {
    var recognizers: [SpeechRecognizer] { get }

    var diarizer: SpeakerDiarizer? { get }

    var forcedAligner: ForcedAligner? { get }

    var voiceActivityDetector: VoiceActivityDetector? { get }

    func run(
        m4aPath: String,
        trackExtractor: TrackExtracting,
        sttSampleRate: Int,
        onProgress: (@Sendable (PipelineProgress) -> Void)?
    ) async throws -> PipelineResult
}

extension TranscriptionPipeline {
    public func run(m4aPath: String, trackExtractor: TrackExtracting, sttSampleRate: Int) async throws -> PipelineResult {
        try await run(m4aPath: m4aPath, trackExtractor: trackExtractor, sttSampleRate: sttSampleRate, onProgress: nil)
    }

    public var forcedAligner: ForcedAligner? { nil }

    public var voiceActivityDetector: VoiceActivityDetector? { nil }
}

public struct PipelineResult: Codable, Sendable {
    public let labeledWords: [LabeledWord]
    public let speakers: [String]
    public let duration: Double
    public let speakerEmbeddings: [String: [Float]]?
    public let attributionDebug: AttributionDebugReport?
    public let micEchoSegmentsDropped: Int?
    public let diarization: DiarizationSummary?
    public let callNames: [String: String]?
    public let callVoiceSeconds: [String: Double]?

    public init(
        labeledWords: [LabeledWord],
        speakers: [String],
        duration: Double,
        speakerEmbeddings: [String: [Float]]? = nil,
        attributionDebug: AttributionDebugReport? = nil,
        micEchoSegmentsDropped: Int? = nil,
        diarization: DiarizationSummary? = nil,
        callNames: [String: String]? = nil,
        callVoiceSeconds: [String: Double]? = nil
    ) {
        self.labeledWords = labeledWords
        self.speakers = speakers
        self.duration = duration
        self.speakerEmbeddings = speakerEmbeddings
        self.attributionDebug = attributionDebug
        self.micEchoSegmentsDropped = micEchoSegmentsDropped
        self.diarization = diarization
        self.callNames = callNames
        self.callVoiceSeconds = callVoiceSeconds
    }
}

public struct LabeledWord: Codable, Sendable {
    public let word: TranscriptionWord
    public let speaker: String

    public init(word: TranscriptionWord, speaker: String) {
        self.word = word
        self.speaker = speaker
    }
}
