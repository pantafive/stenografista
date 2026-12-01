import FluidAudio
import Foundation

public final class EchoFilter: @unchecked Sendable {
    private let hostVoiceprint: HostVoiceprintManager

    private let similarityThreshold: Float

    private static let minSamplesFor16kHz = 16000

    public init(
        hostVoiceprint: HostVoiceprintManager,
        similarityThreshold: Float = 0.65
    ) {
        self.hostVoiceprint = hostVoiceprint
        self.similarityThreshold = similarityThreshold
    }

    public func filterEcho(
        segments: [DiarizationSegment],
        systemSamples: [Float],
        sampleRate: Int
    ) async -> [DiarizationSegment] {
        guard !segments.isEmpty else { return segments }

        guard hostVoiceprint.currentVoiceprint != nil else {
            Log.info("Echo filter: no host voiceprint stored — skipping", tag: "EchoFilter")
            return segments
        }

        let speakerSegments = groupBySpeaker(segments)
        var echoSpeakers: Set<String> = []

        let manager: DiarizerManager
        do {
            let models = try await ModelLoadCoordinator.run("wespeaker-echo") { heartbeat in
                try await DiarizerModels.load(progressHandler: { _ in heartbeat() })
            }
            manager = DiarizerManager()
            manager.initialize(models: models)
        } catch {
            Log.info("Echo filter: failed to load embedding model: \(error) — skipping", tag: "EchoFilter")
            return segments
        }
        defer { manager.cleanup() }

        for (speakerId, speakerSegs) in speakerSegments {
            guard let representative = findRepresentativeSegment(speakerSegs) else {
                Log.info(
                    "Echo filter: no suitable segment for \(speakerId) — keeping",
                    tag: "EchoFilter"
                )
                continue
            }

            let startSample = Int(representative.startTime * Double(sampleRate))
            let endSample = min(
                Int(representative.endTime * Double(sampleRate)),
                systemSamples.count
            )

            guard endSample > startSample else { continue }
            let chunk = Array(systemSamples[startSample..<endSample].prefix(HostVoiceprintManager.maxEmbeddingSamples))

            guard chunk.count >= Self.minSamplesFor16kHz else {
                Log.info(
                    "Echo filter: \(speakerId) segment too short " +
                    "(\(chunk.count) samples) — keeping",
                    tag: "EchoFilter"
                )
                continue
            }

            do {
                let embedding = try manager.extractSpeakerEmbedding(from: chunk)
                let similarity = hostVoiceprint.similarity(to: embedding)

                if let similarity {
                    let simStr = String(format: "%.3f", similarity)
                    if similarity >= similarityThreshold {
                        echoSpeakers.insert(speakerId)
                        Log.info(
                            "Echo filter: \(speakerId) matches host " +
                            "(similarity=\(simStr) >= \(similarityThreshold)) — removing",
                            tag: "EchoFilter"
                        )
                    } else {
                        Log.info(
                            "Echo filter: \(speakerId) does not match host " +
                            "(similarity=\(simStr) < \(similarityThreshold)) — keeping",
                            tag: "EchoFilter"
                        )
                    }
                }
            } catch {
                Log.info(
                    "Echo filter: embedding extraction failed for \(speakerId): \(error) — keeping",
                    tag: "EchoFilter"
                )
            }
        }

        if echoSpeakers.isEmpty {
            Log.info("Echo filter: no echo speakers detected", tag: "EchoFilter")
            return segments
        }

        let filtered = segments.filter { !echoSpeakers.contains($0.speakerId) }
        let removedCount = segments.count - filtered.count
        Log.info(
            "Echo filter: removed \(removedCount) segments from \(echoSpeakers.count) " +
            "echo speaker(s): \(echoSpeakers.sorted().joined(separator: ", "))",
            tag: "EchoFilter"
        )
        return filtered
    }

    // MARK: - Internal Helpers

    func groupBySpeaker(
        _ segments: [DiarizationSegment]
    ) -> [String: [DiarizationSegment]] {
        var grouped: [String: [DiarizationSegment]] = [:]
        for segment in segments {
            grouped[segment.speakerId, default: []].append(segment)
        }
        return grouped
    }

    func findRepresentativeSegment(
        _ segments: [DiarizationSegment]
    ) -> DiarizationSegment? {
        guard !segments.isEmpty else { return nil }

        let longSegments = segments.filter { ($0.endTime - $0.startTime) >= 2.0 }
        if let best = longSegments.max(by: { ($0.endTime - $0.startTime) < ($1.endTime - $1.startTime) }) {
            return best
        }

        return segments.max(by: { ($0.endTime - $0.startTime) < ($1.endTime - $1.startTime) })
    }
}
