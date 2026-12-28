import AVFoundation
import Foundation
@testable import Stenografista
import Testing

// MARK: - Settle window

@Test func configChangeRightAfterAttachWaitsForTheDeadline() {
    let attached = Date()
    let action = MicRouteGuard.configChangeAction(
        now: attached.addingTimeInterval(1), attachedAt: attached, engineRunning: true
    )
    #expect(action == .verify(after: 4))
}

@Test func configChangeOnAStoppedEngineRestartsEvenInsideTheWindow() {
    let attached = Date()
    let action = MicRouteGuard.configChangeAction(
        now: attached.addingTimeInterval(0.5), attachedAt: attached, engineRunning: false
    )
    #expect(action == .restart(after: MicRouteGuard.debounce))
}

@Test func configChangeAfterTheWindowRestarts() {
    let attached = Date()
    let action = MicRouteGuard.configChangeAction(
        now: attached.addingTimeInterval(10), attachedAt: attached, engineRunning: true
    )
    #expect(action == .restart(after: MicRouteGuard.debounce))
}

@Test func onlyABufferFromTheNewEngineCountsAsFlowing() {
    let attached = Date()
    let now = attached.addingTimeInterval(5)
    #expect(MicRouteGuard.isFlowing(lastBufferAt: now.addingTimeInterval(-0.2), attachedAt: attached, now: now))
    #expect(!MicRouteGuard.isFlowing(lastBufferAt: attached.addingTimeInterval(-0.1), attachedAt: attached, now: now))
    #expect(!MicRouteGuard.isFlowing(lastBufferAt: now.addingTimeInterval(-2), attachedAt: attached, now: now))
    #expect(!MicRouteGuard.isFlowing(lastBufferAt: nil, attachedAt: attached, now: now))
}

@Test func stallNeedsBothAnOldAttachAndNoRecentBuffer() {
    let attached = Date()
    #expect(!MicRouteGuard.isStalled(lastBufferAt: nil, attachedAt: attached, now: attached.addingTimeInterval(3)))
    #expect(MicRouteGuard.isStalled(lastBufferAt: nil, attachedAt: attached, now: attached.addingTimeInterval(6)))
    let now = attached.addingTimeInterval(60)
    #expect(!MicRouteGuard.isStalled(lastBufferAt: now.addingTimeInterval(-1), attachedAt: attached, now: now))
    #expect(MicRouteGuard.isStalled(lastBufferAt: now.addingTimeInterval(-6), attachedAt: attached, now: now))
}

@Test func onlyARouteThatNeverDeliveredCountsAsSilent() {
    let attached = Date()
    let now = attached.addingTimeInterval(60)
    #expect(MicRouteGuard.isSilent(lastBufferAt: nil, attachedAt: attached, now: now))
    #expect(MicRouteGuard.isSilent(lastBufferAt: attached.addingTimeInterval(-1), attachedAt: attached, now: now))
    #expect(!MicRouteGuard.isSilent(lastBufferAt: attached.addingTimeInterval(1), attachedAt: attached, now: now))
    #expect(!MicRouteGuard.isSilent(lastBufferAt: nil, attachedAt: attached, now: attached.addingTimeInterval(3)))
}

// MARK: - Storm guard

@Test func stormGuardDefersTheFourthRestartUntilTheOldestAgesOut() {
    var guardState = MicRouteGuard()
    let t0 = Date()
    for offset in [0.0, 5, 10] {
        #expect(guardState.deferral(now: t0.addingTimeInterval(offset)) == nil)
        guardState.record(t0.addingTimeInterval(offset))
    }
    #expect(guardState.deferral(now: t0.addingTimeInterval(12)) == t0.addingTimeInterval(30))
    #expect(guardState.deferral(now: t0.addingTimeInterval(30)) == nil)
}

@Test func restartsSpreadOverTimeNeverTripTheStormGuard() {
    var guardState = MicRouteGuard()
    let t0 = Date()
    for step in 0..<10 {
        let now = t0.addingTimeInterval(Double(step) * 11)
        #expect(guardState.deferral(now: now) == nil)
        guardState.record(now)
    }
}

// MARK: - Gap

@Test func gapExcludesTheAudioTheFirstNewBufferCarries() {
    let last = Date()
    let first = last.addingTimeInterval(0.9)
    #expect(MicRouteGuard.gapMs(since: last, firstBufferAt: first, carried: 0.1) == 800)
    #expect(MicRouteGuard.gapMs(since: last, firstBufferAt: last.addingTimeInterval(0.05), carried: 0.1) == 0)
}

// MARK: - Rate conversion

private func sineBuffer(rate: Double, frames: Int) throws -> AVAudioPCMBuffer {
    let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
    buffer.frameLength = AVAudioFrameCount(frames)
    let data = try #require(buffer.floatChannelData)[0]
    for i in 0..<frames { data[i] = 0.3 * sin(2 * .pi * 440 * Float(i) / Float(rate)) }
    return buffer
}

@Test func tapPipelineResamplesANewDeviceIntoTheTrackRate() throws {
    let input = try sineBuffer(rate: 24000, frames: 2400)
    let pipeline = try MicTapPipeline(inputFormat: input.format, outputRate: 48000, channels: 1)
    #expect(pipeline.resamples)
    var frames = 0
    for _ in 0..<10 { frames += pipeline.process(input).count / 2 }
    #expect(frames > 47000 && frames <= 48064, "got \(frames) frames")
}

@Test func tapPipelinePassesTheSameRateThroughFrameForFrame() throws {
    let input = try sineBuffer(rate: 48000, frames: 4800)
    let pipeline = try MicTapPipeline(inputFormat: input.format, outputRate: 48000, channels: 2)
    #expect(!pipeline.resamples)
    #expect(pipeline.process(input).count == 4800 * 2 * 2)
}

// MARK: - Metadata

@Test func micRestartsRoundTripThroughYAML() throws {
    var meta = RecordingMetadata(createdAt: Date(timeIntervalSince1970: 1_700_000_000))
    meta.micRestarts = [
        MicRestart(atSeconds: 12.3, gapMs: 420, from: "MacBook Pro Microphone", to: "AirPods: Pro", reason: .defaultInputChanged),
        MicRestart(atSeconds: 60, gapMs: nil, from: nil, to: "USB Mic", reason: .engineStopped)
    ]
    let parsed = try #require(RecordingMetadata.parse(yaml: meta.toYAML()))
    #expect(parsed.micRestarts == meta.micRestarts)
}

@Test func appendMicRestartKeepsOtherFieldsAndSkipsAMissingFile() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mic-restart-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let path = dir.appendingPathComponent("x_meta.yaml").path
    let restart = MicRestart(atSeconds: 5, gapMs: 300, from: "A", to: "B", reason: .configurationChange)

    RecordingMetadataStore.appendMicRestart(restart, at: path)
    #expect(!FileManager.default.fileExists(atPath: path))

    var meta = RecordingMetadata()
    meta.title = "Call"
    try RecordingMetadataStore.save(meta, to: path)
    RecordingMetadataStore.appendMicRestart(restart, at: path)
    RecordingMetadataStore.saveUserTitle("Renamed", to: path)
    let loaded = try #require(RecordingMetadataStore.load(from: path))
    #expect(loaded.micRestarts == [restart])
    #expect(loaded.title == "Renamed")
}
