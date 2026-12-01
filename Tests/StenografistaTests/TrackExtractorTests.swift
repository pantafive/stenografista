import AVFoundation
import FluidAudio
import Foundation
@testable import Stenografista
import Testing

// MARK: - Fixtures

private func tempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TrackExtractorTests_\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func signal(seconds: Double, rate: Double, seed: UInt64) -> [Float] {
    var state = seed
    return (0..<Int(seconds * rate)).map { i in
        state = state &* 6364136223846793005 &+ 1442695040888963407
        let noise = Float(Int64(bitPattern: state >> 11) % 1000) / 1000 * 0.02
        let t = Double(i) / rate
        let tones = sin(2 * .pi * 220 * t) + 0.5 * sin(2 * .pi * 1330 * t + Double(seed))
        return Float(0.2 * tones * (0.5 + 0.5 * sin(2 * .pi * 0.7 * t))) + noise
    }
}

private func writeWAV(_ samples: [Float], rate: Int, to path: String) throws {
    let writer = WAVWriter()
    try writer.start(at: path, sampleRate: rate, channels: 1, bitsPerSample: 16)
    var pcm = Data(capacity: samples.count * 2)
    for s in samples {
        var v = Int16(max(-1, min(1, s)) * 32767).littleEndian
        withUnsafeBytes(of: &v) { pcm.append(contentsOf: $0) }
    }
    try writer.write(pcm)
    try writer.stop()
}

private func makeRecording(in dir: URL, seconds: Double) async throws -> String {
    let mic = dir.appendingPathComponent("r_mic.wav").path
    let system = dir.appendingPathComponent("r_system.wav").path
    let merged = dir.appendingPathComponent("r_merged.m4a").path
    try writeWAV(signal(seconds: seconds, rate: 48000, seed: 1), rate: 48000, to: mic)
    try writeWAV(signal(seconds: seconds, rate: 48000, seed: 2), rate: 48000, to: system)
    try await AudioMerger().merge(micPath: mic, systemPath: system, outputPath: merged)
    return merged
}

private func makeSingleTrack(in dir: URL, seconds: Double, channels: Int = 1) throws -> String {
    let path = dir.appendingPathComponent("single\(channels).m4a")
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: channels,
        AVEncoderBitRateKey: 64000 * channels
    ]
    let file = try AVAudioFile(forWriting: path, settings: settings)
    let frames = Int(seconds * 48000)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames)))
    buffer.frameLength = AVAudioFrameCount(frames)
    for c in 0..<channels {
        let channel = try #require(buffer.floatChannelData?[c])
        for (i, s) in signal(seconds: seconds, rate: 48000, seed: UInt64(3 + c)).enumerated() { channel[i] = s }
    }
    try file.write(from: buffer)
    return path.path
}

private func fileChannels(_ path: String) throws -> [[Float]] {
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
    try file.read(into: buffer)
    return try (0..<Int(buffer.format.channelCount)).map { c in
        Array(UnsafeBufferPointer(start: try #require(buffer.floatChannelData?[c]), count: Int(buffer.frameLength)))
    }
}

// MARK: - Tests

@Test(.timeLimit(.minutes(1))) func decodingTheSameRecordingTwiceIsBitIdentical() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let recording = try await makeRecording(in: dir, seconds: 10)
    let extractor = TrackExtractor()
    for track in 0..<3 {
        let first = try await extractor.extractTrack(at: track, from: recording, targetSampleRate: 16000)
        #expect(first.count > 150_000)
        for _ in 0..<4 {
            let again = try await extractor.extractTrack(at: track, from: recording, targetSampleRate: 16000)
            #expect(again.elementsEqual(first), "track \(track): \(again.count) vs \(first.count) samples")
        }
    }
}

@Test(.timeLimit(.minutes(1))) func singleTrackDecodeEqualsFluidAudioConverter() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let path = try makeSingleTrack(in: dir, seconds: 12)
    let ours = try await TrackExtractor().extractTrack(at: 0, from: path, targetSampleRate: 16000)
    let fluid = try AudioConverter().resampleAudioFile(path: path)
    #expect(ours.count == fluid.count)
    #expect(ours.elementsEqual(fluid))
}

@Test(.timeLimit(.minutes(1))) func decodeAtTheFileRateEqualsTheFileDecode() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let path = try makeSingleTrack(in: dir, seconds: 2)
    let native = try await TrackExtractor().extractTrack(at: 0, from: path, targetSampleRate: 48000)
    let file = try fileChannels(path)
    #expect(native.count == file[0].count)
    #expect(native.elementsEqual(file[0]))
}

@Test(.timeLimit(.minutes(1))) func stereoTrackIsDownmixedAtTheReadersGain() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let path = try makeSingleTrack(in: dir, seconds: 2, channels: 2)
    let native = try await TrackExtractor().extractTrack(at: 0, from: path, targetSampleRate: 48000)
    let file = try fileChannels(path)
    let gain = Float(0.5).squareRoot()
    #expect(native.count == file[0].count)
    #expect(native.elementsEqual(zip(file[0], file[1]).map { ($0 + $1) * gain }))
}
