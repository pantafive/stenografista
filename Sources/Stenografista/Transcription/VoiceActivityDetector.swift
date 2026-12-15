import FluidAudio
import Foundation

public final class VoiceActivityDetector: @unchecked Sendable {
    private var vadManager: VadManager?
    private let lock = NSLock()

    public let threshold: Float

    public init(threshold: Float = 0.5) {
        self.threshold = threshold
    }

    public func loadModel() async throws {
        let config = VadConfig(
            defaultThreshold: threshold,
            computeUnits: .cpuAndNeuralEngine
        )
        FluidModelRevisions.apply()
        let mgr = try await VadManager(config: config)
        lock.withLock { vadManager = mgr }
    }

    public func unloadModel() {
        lock.withLock { vadManager = nil }
        Log.info("VAD model unloaded", tag: "VAD")
    }

    public struct SegmentMap: Sendable {
        public let compactStart: Int
        public let compactEnd: Int
        public let originalStartTime: Double
        public let originalEndTime: Double
    }

    public struct Compaction: Sendable {
        public let samples: [Float]
        public let segmentMap: [SegmentMap]
        /// Where each speech region lies in `samples`, in seconds; nil when the audio passed through unfiltered.
        public let speechRanges: [Range<TimeInterval>]?
    }

    public func filter(samples: [Float], sampleRate: Int) async throws -> Compaction {
        precondition(sampleRate == 16000, "VoiceActivityDetector requires 16kHz input, got \(sampleRate)Hz")
        guard let mgr = lock.withLock({ vadManager }) else {
            Log.info("VAD model not loaded — passing audio through unfiltered", tag: "VAD")
            return Self.passthrough(samples: samples, sampleRate: sampleRate)
        }

        guard !samples.isEmpty else {
            return Compaction(samples: [], segmentMap: [], speechRanges: [])
        }

        let segConfig = VadSegmentationConfig(
            minSpeechDuration: 0.5,
            minSilenceDuration: 0.75,
            maxSpeechDuration: .infinity,
            speechPadding: 0.4
        )

        let segments = try await mgr.segmentSpeech(samples, config: segConfig)

        guard !segments.isEmpty else {
            Log.info("VAD: no speech segments detected — passing audio through unfiltered", tag: "VAD")
            return Self.passthrough(samples: samples, sampleRate: sampleRate)
        }

        let totalDuration = Double(samples.count) / Double(sampleRate)
        let speechDuration = segments.reduce(0.0) { $0 + $1.duration }
        let filteredPct = Int((1.0 - speechDuration / totalDuration) * 100)
        Log.info(
            "VAD: \(segments.count) speech segments, " +
            "\(String(format: "%.1f", speechDuration))s speech / " +
            "\(String(format: "%.1f", totalDuration))s total " +
            "(\(filteredPct)% filtered)",
            tag: "VAD"
        )

        var compactSamples: [Float] = []
        var segmentMap: [SegmentMap] = []
        compactSamples.reserveCapacity(Int(speechDuration * Double(sampleRate)))

        for segment in segments {
            let startSample = max(0, min(segment.startSample(sampleRate: sampleRate), samples.count))
            let endSample = max(startSample, min(segment.endSample(sampleRate: sampleRate), samples.count))
            guard endSample > startSample else { continue }

            let compactStart = compactSamples.count
            compactSamples.append(contentsOf: samples[startSample..<endSample])
            let compactEnd = compactSamples.count

            segmentMap.append(SegmentMap(
                compactStart: compactStart,
                compactEnd: compactEnd,
                originalStartTime: segment.startTime,
                originalEndTime: segment.endTime
            ))
        }

        if compactSamples.isEmpty {
            return Self.passthrough(samples: samples, sampleRate: sampleRate)
        }

        return Compaction(samples: compactSamples, segmentMap: segmentMap,
                          speechRanges: Self.speechRanges(segmentMap, sampleRate: sampleRate))
    }

    static func speechRanges(_ map: [SegmentMap], sampleRate: Int) -> [Range<TimeInterval>] {
        map.map { Double($0.compactStart) / Double(sampleRate)..<Double($0.compactEnd) / Double(sampleRate) }
    }

    public func remapTimestamps(
        _ words: [TranscriptionWord],
        map segmentMap: [SegmentMap],
        sampleRate: Int
    ) -> [TranscriptionWord] {
        guard !segmentMap.isEmpty else { return words }

        if segmentMap.count == 1,
           segmentMap[0].compactStart == 0,
           abs(segmentMap[0].originalStartTime) < 0.001 {
            return words
        }

        return words.map { word in
            let remappedStart = remapTime(word.startTime, sampleRate: sampleRate, map: segmentMap)
            let remappedEnd = remapTime(word.endTime, sampleRate: sampleRate, map: segmentMap)
            return TranscriptionWord(
                text: word.text,
                startTime: remappedStart,
                endTime: max(remappedStart, remappedEnd),
                confidence: word.confidence
            )
        }
    }

    // MARK: - Private helpers

    static func passthrough(samples: [Float], sampleRate: Int) -> Compaction {
        let totalDuration = Double(samples.count) / Double(sampleRate)
        let identity = SegmentMap(
            compactStart: 0,
            compactEnd: samples.count,
            originalStartTime: 0.0,
            originalEndTime: totalDuration
        )
        return Compaction(samples: samples, segmentMap: [identity], speechRanges: nil)
    }

    private func remapTime(_ compactTime: Double, sampleRate: Int, map: [SegmentMap]) -> Double {
        let compactSample = Int(compactTime * Double(sampleRate))

        for entry in map {
            if compactSample >= entry.compactStart, compactSample < entry.compactEnd {
                let offsetInSegment = compactSample - entry.compactStart
                let segmentDuration = entry.originalEndTime - entry.originalStartTime
                let segmentSamples = entry.compactEnd - entry.compactStart
                if segmentSamples > 0 {
                    let fraction = Double(offsetInSegment) / Double(segmentSamples)
                    return entry.originalStartTime + fraction * segmentDuration
                }
                return entry.originalStartTime
            }
        }

        if let last = map.last {
            return last.originalEndTime
        }
        return compactTime
    }
}
