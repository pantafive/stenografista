import Foundation

enum WindowedDiarization {
    static let windowSeconds = 900
    static let minimumWindowSeconds = 60
    static let contextSeconds = 10

    static func recover(
        _ diarizer: SpeakerDiarizer, samples: [Float], sampleRate: Int, tag: String
    ) async throws -> (segments: [DiarizationSegment], summary: DiarizationSummary)? {
        guard let capacity = diarizer.maxSpeakers, sampleRate > 0,
              samples.count > minimumWindowSeconds * sampleRate else { return nil }
        let minimumSamples = minimumWindowSeconds * sampleRate
        let windowSamples = min(windowSeconds * sampleRate, max(minimumSamples, samples.count / 2))
        let contextSamples = contextSeconds * sampleRate
        var recovered: [DiarizationSegment] = []
        var nextSpeaker = 0
        var peakSlots = 0
        var windows = 0

        var pending = stride(from: 0, to: samples.count, by: windowSamples).map {
            $0..<min($0 + windowSamples, samples.count)
        }.reversed().map { $0 }
        while let core = pending.popLast() {
            try Task.checkCancellation()
            let coreStart = core.lowerBound
            let coreEnd = core.upperBound
            let start = max(0, coreStart - contextSamples)
            let end = min(samples.count, coreEnd + contextSamples)
            let segments: [DiarizationSegment]
            do {
                segments = try await diarizer.diarize(Array(samples[start..<end]), sampleRate: sampleRate)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                Log.info("Windowed diarization failed: \(error) — retaining blocked full-recording labels", tag: tag)
                return nil
            }
            try Task.checkCancellation()
            let ids = Set(segments.map(\.speakerId)).sorted()
            if ids.count >= capacity {
                guard core.count > minimumSamples else {
                    Log.info("Windowed diarization still uses all \(capacity) slots — retaining blocked full-recording labels", tag: tag)
                    return nil
                }
                let middle = coreStart + max(minimumSamples, core.count / 2)
                pending.append(middle..<coreEnd)
                pending.append(coreStart..<middle)
                continue
            }
            peakSlots = max(peakSlots, ids.count)
            var names: [String: String] = [:]
            for id in ids {
                names[id] = "SPEAKER_\(nextSpeaker)"
                nextSpeaker += 1
            }
            let offset = Double(start) / Double(sampleRate)
            let lower = Double(coreStart) / Double(sampleRate)
            let upper = Double(coreEnd) / Double(sampleRate)
            for segment in segments {
                let from = max(lower, segment.startTime + offset)
                let to = min(upper, segment.endTime + offset)
                guard to > from, let name = names[segment.speakerId] else { continue }
                recovered.append(DiarizationSegment(speakerId: name, startTime: from, endTime: to))
            }
            windows += 1
        }
        guard !recovered.isEmpty else { return nil }
        Log.info("Recovered saturated diarization in \(windows) windows (peak \(peakSlots)/\(capacity) slots)", tag: tag)
        return (recovered, DiarizationSummary(slotsUsed: peakSlots, slotCount: capacity, windowCount: windows))
    }
}
