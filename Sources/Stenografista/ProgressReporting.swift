import Foundation

public enum PipelineProgress: Equatable, Sendable {
    case extractingAudio
    case transcribing(track: Int, of: Int)
    case transcribingChunk(chunk: Int, of: Int)
    case transcribingPercent(Int)
    case aligningWords
    case diarizing
    case writingTranscript

    case loadingModels

    case detectingLanguage
    case summarizing
    case summarizingChunk(chunk: Int, of: Int)
    case extracting(chunk: Int, of: Int)
    case drafting
    case critiquing(check: String)
    case downloadingModel(percent: Int)
    case loadingModelWeights
    case retryingModelDownload

    public var displayText: String {
        switch self {
        case .extractingAudio:
            return "Extracting audio..."
        case .transcribing(let track, let total):
            if total > 1 {
                return "Transcribing (track \(track)/\(total))..."
            }
            return "Transcribing..."
        case .transcribingChunk(let chunk, let total):
            return "Transcribing (chunk \(chunk)/\(total))..."
        case .transcribingPercent(let percent):
            return "Transcribing (\(percent)%)..."
        case .aligningWords:
            return "Aligning words..."
        case .diarizing:
            return "Diarizing speakers..."
        case .writingTranscript:
            return "Writing transcript..."
        case .loadingModels:
            return "Loading models..."
        case .detectingLanguage:
            return "Detecting language..."
        case .summarizing:
            return "Summarizing..."
        case .summarizingChunk(let chunk, let total):
            return "Summarizing (\(chunk)/\(total))..."
        case .extracting(let chunk, let total):
            return "Extracting facts (\(chunk)/\(total))..."
        case .drafting:
            return "Drafting summary..."
        case .critiquing(let check):
            return "Checking \(check)..."
        case .downloadingModel(let percent):
            return "Downloading model... \(percent)%"
        case .loadingModelWeights:
            return "Loading model..."
        case .retryingModelDownload:
            return "Retrying model download..."
        }
    }

    public var compactText: String {
        switch self {
        case .extractingAudio:
            return "Extracting audio"
        case .transcribing(let track, let total):
            if total > 1 {
                return "Transcribing track \(track)/\(total)"
            }
            return "Transcribing"
        case .transcribingChunk(let chunk, let total):
            return "Transcribing chunk \(chunk)/\(total)"
        case .transcribingPercent(let percent):
            return "Transcribing \(percent)%"
        case .aligningWords:
            return "Aligning words"
        case .diarizing:
            return "Diarizing speakers"
        case .writingTranscript:
            return "Writing transcript"
        case .loadingModels:
            return "Loading models"
        case .detectingLanguage:
            return "Detecting language"
        case .summarizing:
            return "Summarizing"
        case .summarizingChunk(let chunk, let total):
            return "Summarizing \(chunk)/\(total)"
        case .extracting(let chunk, let total):
            return "Extracting facts \(chunk)/\(total)"
        case .drafting:
            return "Drafting summary"
        case .critiquing(let check):
            return "Checking \(check)"
        case .downloadingModel(let percent):
            return "Downloading model \(percent)%"
        case .loadingModelWeights:
            return "Loading model"
        case .retryingModelDownload:
            return "Retrying model download"
        }
    }
}
