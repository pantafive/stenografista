import AVFAudio
import Foundation
import GigaAM
@testable import Stenografista
import Testing

/// Recognizes a fixture through the library; skipped unless the model store already holds the weights,
/// so the run never downloads them. `GIGAAM_MODEL_STORE` points at a store other than the default.
private let gigaAMStore: ModelStore = ProcessInfo.processInfo.environment["GIGAAM_MODEL_STORE"]
    .map { ModelStore(directory: URL(fileURLWithPath: $0, isDirectory: true)) } ?? .default

private let gigaAMWeightsPresent = gigaAMStore.isDownloaded(GigaAMMLXSpeechRecognizer.defaultModel)

@Test(.enabled(if: gigaAMWeightsPresent), .timeLimit(.minutes(2)))
func gigaAMTranscribesFixture() async throws {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/ru-short.wav")
    let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
    try file.read(into: buffer)
    #expect(file.processingFormat.sampleRate == 16000)
    let channel = try #require(buffer.floatChannelData?[0])
    let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))

    let recognizer = GigaAMMLXSpeechRecognizer(store: gigaAMStore, retireLegacyCache: { /* keep the real cache */ })
    try await recognizer.loadModels()
    defer { recognizer.unloadModels() }
    let words = try await recognizer.transcribe(samples, sampleRate: 16000)

    let text = words.map(\.text).joined(separator: " ").lowercased()
    #expect(text.contains("кочеток залез на орешню рвать орехи"), "\(text)")
    #expect(words.allSatisfy { $0.startTime <= $0.endTime && $0.endTime <= 6.0 })
    #expect(zip(words, words.dropFirst()).allSatisfy { $0.startTime <= $1.startTime })
}

@Test func gigaAMCancellationBecomesCancellationError() async {
    await #expect(throws: CancellationError.self) {
        try await GigaAMMLXSpeechRecognizer.mapCancellation { () async throws -> Int in
            throw GigaAMError(.cancelled, "cancelled")
        }
    }
    await #expect(throws: GigaAMError.self) {
        try await GigaAMMLXSpeechRecognizer.mapCancellation { () async throws -> Int in
            throw GigaAMError(.downloadFailed, "offline")
        }
    }
}

@Test func gigaAMDiskAndChecksumFailuresAreNotRetried() {
    #expect(!GigaAMMLXSpeechRecognizer.isRetryable(GigaAMError(.storageFailed, "disk full")))
    #expect(!GigaAMMLXSpeechRecognizer.isRetryable(GigaAMError(.checksumMismatch, "digest")))
    #expect(GigaAMMLXSpeechRecognizer.isRetryable(GigaAMError(.downloadFailed, "offline")))
    #expect(GigaAMMLXSpeechRecognizer.isRetryable(GigaAMError(.invalidModel, "unreadable")))
    #expect(GigaAMMLXSpeechRecognizer.isRetryable(CancellationError()))
}
