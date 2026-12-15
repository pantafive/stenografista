import AVFAudio
import Foundation
import GigaAM
@testable import Stenografista
import Testing

/// Recognizes a fixture through the library; skipped unless the model store already holds the weights,
/// so the run never downloads them. `GIGAAM_MODEL_STORE` points at a store other than the default.
private let gigaAMStore: ModelStore = ProcessInfo.processInfo.environment["GIGAAM_MODEL_STORE"]
    .map { ModelStore(directory: URL(fileURLWithPath: $0, isDirectory: true)) } ?? .default

/// Loading the model takes about 5 GB of memory, too much for the fast suite.
private let gigaAMWeightsPresent = slowTestsEnabled && gigaAMStore.isDownloaded(GigaAMMLXSpeechRecognizer.defaultModel)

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
    let percents = PercentLog()
    recognizer.onPercentProgress = { percents.append($0) }
    let words = try await recognizer.transcribe(samples, sampleRate: 16000)
    #expect(percents.values.last == 100 && percents.values == percents.values.sorted(), "\(percents.values)")

    let text = words.map(\.text).joined(separator: " ").lowercased()
    #expect(text.contains("кочеток залез на орешню рвать орехи"), "\(text)")
    #expect(words.allSatisfy { $0.startTime <= $0.endTime && $0.endTime <= 6.0 })
    #expect(zip(words, words.dropFirst()).allSatisfy { $0.startTime <= $1.startTime })
}

@Test func gigaAMChecksumAndDiskFailuresStopModelRetries() {
    for code in [GigaAMError.Code.checksumMismatch, .storageFailed] {
        let error = ModelLoadCoordinator.LoadError.failed(
            label: "gigaam-asr", attempts: 1, underlying: GigaAMError(code, "multilingual-v2-rnnt/model.safetensors")
        )
        #expect(!PostRecordingPipeline.isRetryableError(error))
        #expect(!PostRecordingPipeline.isRetryableError(GigaAMError(code, "model.safetensors")))
    }
    let offline = ModelLoadCoordinator.LoadError.failed(
        label: "gigaam-asr", attempts: 3, underlying: GigaAMError(.downloadFailed, "offline")
    )
    #expect(PostRecordingPipeline.isRetryableError(offline))
}

@Test func gigaAMNeedsMoreFreeMemoryThanOtherSpeechModels() {
    #expect(MemoryPressureGuard.transcriptionMinimumBytes(for: .gigaam) >= 5_500_000_000)
    #expect(MemoryPressureGuard.transcriptionMinimumBytes(for: .parakeet) == MemoryPressureGuard.transcriptionMinimumBytes)
    #expect(MemoryPressureGuard.transcriptionMinimumBytes(for: .whisperSmall) == MemoryPressureGuard.transcriptionMinimumBytes)
}

private final class PercentLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Int] = []
    var values: [Int] { lock.withLock { stored } }
    func append(_ value: Int) { lock.withLock { stored.append(value) } }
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

@Test func gigaAMRecognizesTheAppSpeechRegions() {
    let regions: [Range<TimeInterval>] = [0..<4.5, 4.5..<41.2, 41.2..<43]
    #expect(GigaAMMLXSpeechRecognizer.segmentation(speechRanges: regions) == .ranges(regions))
    #expect(GigaAMMLXSpeechRecognizer.segmentation(speechRanges: nil) == .voiceActivity())
}

@Test func gigaAMHintsEnglishOnlyWithRussian() {
    #expect(GigaAMMLXSpeechRecognizer.languageHint(for: "ru") == "ru-en")
}

@Test func gigaAMKeepsTheChosenLanguage() {
    #expect(GigaAMMLXSpeechRecognizer.languageHint(for: "de") == "de")
    #expect(GigaAMMLXSpeechRecognizer.languageHint(for: "en") == "en")
    #expect(GigaAMMLXSpeechRecognizer.languageHint(for: nil) == nil)
    #expect(GigaAMMLXSpeechRecognizer.languageHint(for: "ja") == nil)
}

@Test func gigaAMDiskAndChecksumFailuresAreNotRetried() {
    #expect(!GigaAMMLXSpeechRecognizer.isRetryable(GigaAMError(.unsupportedLanguage, "xx")))
    #expect(!GigaAMMLXSpeechRecognizer.isRetryable(GigaAMError(.storageFailed, "disk full")))
    #expect(!GigaAMMLXSpeechRecognizer.isRetryable(GigaAMError(.checksumMismatch, "digest")))
    #expect(GigaAMMLXSpeechRecognizer.isRetryable(GigaAMError(.downloadFailed, "offline")))
    #expect(GigaAMMLXSpeechRecognizer.isRetryable(GigaAMError(.invalidModel, "unreadable")))
    #expect(GigaAMMLXSpeechRecognizer.isRetryable(CancellationError()))
}
