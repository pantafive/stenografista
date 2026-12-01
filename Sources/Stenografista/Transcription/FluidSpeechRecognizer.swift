import FluidAudio
import Foundation

public final class FluidSpeechRecognizer: SpeechRecognizer, @unchecked Sendable {
    private var manager: AsrManager?
    private let language: Language?
    private let lock = NSLock()

    public init(languageHint: String? = nil) {
        self.language = languageHint.flatMap { Language(rawValue: $0.lowercased()) }
    }

    public func loadModels() async throws {
        FluidModelRevisions.apply()
        let models = try await ModelLoadCoordinator.run("parakeet-asr") { heartbeat in
            try await AsrModels.downloadAndLoad(version: .ultra, progressHandler: { _ in heartbeat() })
        }
        let mgr = AsrManager()
        try await mgr.loadModels(models)
        lock.withLock { manager = mgr }
    }

    public func transcribe(_ samples: [Float], sampleRate _: Int) async throws -> [TranscriptionWord] {
        let mgr: AsrManager = try lock.withLock {
            guard let m = manager else { throw FluidSpeechRecognizerError.modelsNotLoaded }
            return m
        }

        var decoderState = try TdtDecoderState()
        let result = try await mgr.transcribe(samples, decoderState: &decoderState, language: language)

        guard let timings = result.tokenTimings else {
            guard !result.text.isEmpty else { return [] }
            return [TranscriptionWord(
                text: result.text,
                startTime: 0,
                endTime: result.duration,
                confidence: result.confidence
            )]
        }

        return Self.mergeSubwords(timings)
    }

    public func unloadModels() {
        lock.withLock { manager = nil }
    }

    // MARK: - SentencePiece subword merging

    static func mergeSubwords(_ timings: [TokenTiming]) -> [TranscriptionWord] {
        guard !timings.isEmpty else { return [] }

        var words = [TranscriptionWord]()
        var currentText = ""
        var startTime: TimeInterval = 0
        var endTime: TimeInterval = 0
        var minConfidence: Float = 1.0
        var hasWord = false

        for timing in timings {
            let token = timing.token
            let isWordStart = token.hasPrefix(" ") || !hasWord

            if isWordStart, hasWord {
                let trimmed = currentText.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty {
                    words.append(TranscriptionWord(
                        text: trimmed,
                        startTime: startTime.rounded3(),
                        endTime: endTime.rounded3(),
                        confidence: minConfidence
                    ))
                }
                currentText = token
                startTime = timing.startTime
                endTime = timing.endTime
                minConfidence = timing.confidence
            } else {
                if !hasWord {
                    currentText = token
                    startTime = timing.startTime
                } else {
                    currentText += token
                }
                endTime = timing.endTime
                minConfidence = min(minConfidence, timing.confidence)
            }
            hasWord = true
        }

        let trimmed = currentText.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty {
            words.append(TranscriptionWord(
                text: trimmed,
                startTime: startTime,
                endTime: endTime,
                confidence: minConfidence
            ))
        }

        return words
    }
}

public enum FluidSpeechRecognizerError: Error, CustomStringConvertible {
    case modelsNotLoaded

    public var description: String {
        switch self {
        case .modelsNotLoaded:
            return "Speech recognition models not loaded. Call loadModels() first."
        }
    }
}
