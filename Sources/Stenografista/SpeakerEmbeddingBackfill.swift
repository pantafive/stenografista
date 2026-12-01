import FluidAudio
import Foundation

enum SpeakerEmbeddingBackfill {
    private static let worker = Worker()

    static func runIfNeeded(mergedPath: String, onUpdated: @escaping @Sendable () -> Void) {
        Task.detached(priority: .utility) {
            guard await worker.beginOnce(mergedPath) else { return }
            guard await backfill(mergedPath: mergedPath) else { return }
            await MainActor.run { onUpdated() }
        }
    }

    private actor Worker {
        private var attempted = Set<String>()

        func beginOnce(_ path: String) -> Bool {
            guard !attempted.contains(path) else { return false }
            attempted.insert(path)
            return true
        }
    }

    // MARK: - Core

    private static func backfill(mergedPath: String) async -> Bool {
        let metaPath = PathUtils.metaPath(for: mergedPath)
        guard let meta = RecordingMetadataStore.load(from: metaPath) else { return false }
        guard FileManager.default.fileExists(atPath: mergedPath) else { return false }

        let srtPath = PathUtils.transcriptPath(for: mergedPath)
        guard let transcript = try? SRTParser.parse(contentsOf: srtPath) else { return false }

        let metaSpeakers = meta.speakers ?? [:]
        var segmentsByLabel: [String: [DiarizationSegment]] = [:]
        for seg in transcript.segments {
            let label = SRTParser.normalizeSpeakerLabel(seg.speaker)
            guard label != "You", label != "Unknown", seg.endTime > seg.startTime else { continue }
            guard metaSpeakers[label]?.embedding == nil else { continue }
            segmentsByLabel[label, default: []].append(
                DiarizationSegment(speakerId: label, startTime: seg.startTime, endTime: seg.endTime)
            )
        }
        guard !segmentsByLabel.isEmpty else { return false }

        let sampleRate = 16000
        guard let samples = await loadTrackSamples(mergedPath: mergedPath, sampleRate: sampleRate)
        else { return false }

        let manager: DiarizerManager
        do {
            let models = try await ModelLoadCoordinator.run("wespeaker-backfill") { heartbeat in
                try await DiarizerModels.load(progressHandler: { _ in heartbeat() })
            }
            manager = DiarizerManager()
            manager.initialize(models: models)
        } catch {
            Log.info("Embedding model load failed: \(error)", tag: "Backfill")
            return false
        }
        defer { manager.cleanup() }

        let clusterer = SpeakerClusterer()
        var extracted: [String: [Float]] = [:]
        for (label, segments) in segmentsByLabel {
            guard let centroid = clusterer.centroidEmbedding(
                segments: segments, audioSamples: samples,
                sampleRate: sampleRate, manager: manager
            ) else { continue }
            extracted[label] = centroid
        }
        guard !extracted.isEmpty else { return false }

        let saved = RecordingMetadataStore.mutateSpeakers(at: metaPath) { speakers in
            for (label, centroid) in extracted {
                var sm = speakers[label] ?? RecordingMetadata.SpeakerMeta()
                sm.embedding = centroid
                speakers[label] = sm
            }
        }
        guard saved else {
            Log.info("Failed to save meta for \(mergedPath)", tag: "Backfill")
            return false
        }
        Log.info("Backfilled \(extracted.count) speaker embedding(s) for \(mergedPath)", tag: "Backfill")
        return true
    }

    private static func loadTrackSamples(mergedPath: String, sampleRate: Int) async -> [Float]? {
        do {
            let extractor = TrackExtractor()
            let trackCount = try await extractor.audioTrackCount(from: mergedPath)
            let trackIndex = trackCount >= 3 ? 2 : 0
            let samples = try await extractor.extractTrack(
                at: trackIndex, from: mergedPath, targetSampleRate: Float64(sampleRate)
            )
            return samples.isEmpty ? nil : samples
        } catch {
            Log.info("Track extraction failed for \(mergedPath): \(error)", tag: "Backfill")
            return nil
        }
    }
}
