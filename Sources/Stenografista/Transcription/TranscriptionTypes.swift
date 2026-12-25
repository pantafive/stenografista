import Foundation

// MARK: - Attribution debug report

public struct WordAttribution: Codable, Sendable {
    public let word: String
    public let startTime: Double
    public let endTime: Double
    public let micRMS: Float
    public let sysRMS: Float
    public let micActive: Bool
    public let sysActive: Bool
    public let decision: String
    public let reason: String

    public init(
        word: String, startTime: Double, endTime: Double,
        micRMS: Float, sysRMS: Float, micActive: Bool, sysActive: Bool,
        decision: String, reason: String
    ) {
        self.word = word
        self.startTime = startTime
        self.endTime = endTime
        self.micRMS = micRMS
        self.sysRMS = sysRMS
        self.micActive = micActive
        self.sysActive = sysActive
        self.decision = decision
        self.reason = reason
    }
}

public struct DiarizeRemapping: Codable, Sendable {
    public let word: String
    public let startTime: Double
    public let fromLabel: String
    public let toLabel: String
    public let diarizeIndex: Int

    public init(word: String, startTime: Double, fromLabel: String, toLabel: String, diarizeIndex: Int) {
        self.word = word
        self.startTime = startTime
        self.fromLabel = fromLabel
        self.toLabel = toLabel
        self.diarizeIndex = diarizeIndex
    }
}

public struct EchoFilterDecision: Codable, Sendable {
    public let speaker: String
    public let startTime: Double
    public let endTime: Double
    public let similarity: Float?
    public let removed: Bool

    public init(speaker: String, startTime: Double, endTime: Double, similarity: Float?, removed: Bool) {
        self.speaker = speaker
        self.startTime = startTime
        self.endTime = endTime
        self.similarity = similarity
        self.removed = removed
    }
}

public struct AttributionDebugReport: Codable, Sendable {
    public let noiseFloor: Float
    public let micEnergyThreshold: Float
    public let wordAttributions: [WordAttribution]
    public let diarizeRemappings: [DiarizeRemapping]
    public let echoFilterDecisions: [EchoFilterDecision]

    public init(
        noiseFloor: Float,
        micEnergyThreshold: Float,
        wordAttributions: [WordAttribution],
        diarizeRemappings: [DiarizeRemapping],
        echoFilterDecisions: [EchoFilterDecision]
    ) {
        self.noiseFloor = noiseFloor
        self.micEnergyThreshold = micEnergyThreshold
        self.wordAttributions = wordAttributions
        self.diarizeRemappings = diarizeRemappings
        self.echoFilterDecisions = echoFilterDecisions
    }
}

// MARK: - Word-level transcription result

public struct TranscriptionWord: Codable, Sendable, Equatable {
    public let text: String
    public let startTime: Double
    public let endTime: Double
    public let confidence: Float?
    public let attachment: Attachment?

    public init(
        text: String, startTime: Double, endTime: Double, confidence: Float? = nil, attachment: Attachment? = nil
    ) {
        self.text = text
        self.startTime = startTime
        self.endTime = endTime
        self.confidence = confidence
        self.attachment = attachment
    }

    var endsSentence: Bool {
        text.last.map { ".!?…。！？؟।։".contains($0) } ?? false
    }

    var startsWithCapital: Bool {
        text.first(where: \.isLetter)?.isUppercase == true
    }

    func timed(from startTime: Double, to endTime: Double) -> Self {
        Self(text: text, startTime: startTime, endTime: endTime, confidence: confidence, attachment: attachment)
    }
}

// MARK: - Diarization segment

public struct DiarizationSegment: Codable, Sendable, Equatable {
    public let speakerId: String
    public let startTime: Double
    public let endTime: Double

    public init(speakerId: String, startTime: Double, endTime: Double) {
        self.speakerId = speakerId
        self.startTime = startTime
        self.endTime = endTime
    }
}

// MARK: - Transcript segment (speaker-labeled group of words)

public struct TranscriptSegment: Codable, Sendable, Equatable {
    public let speaker: String
    public let startTime: Double
    public let endTime: Double
    public let text: String
    public let words: [TranscriptionWord]

    public init(speaker: String, startTime: Double, endTime: Double, text: String, words: [TranscriptionWord]) {
        self.speaker = speaker
        self.startTime = startTime
        self.endTime = endTime
        self.text = text
        self.words = words
    }
}

// MARK: - Full transcription result

public struct TranscriptionResult: Codable, Sendable {
    public let segments: [TranscriptSegment]
    public let speakers: [String]
    public let duration: Double
    public let language: String?
    public let speakerEmbeddings: [String: [Float]]?
    public let diarizationFailure: String?

    public init(
        segments: [TranscriptSegment],
        speakers: [String],
        duration: Double,
        language: String? = nil,
        speakerEmbeddings: [String: [Float]]? = nil,
        diarizationFailure: String? = nil
    ) {
        self.segments = segments
        self.speakers = speakers
        self.duration = duration
        self.language = language
        self.speakerEmbeddings = speakerEmbeddings
        self.diarizationFailure = diarizationFailure
    }
}
