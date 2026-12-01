import Foundation

// MARK: - Host Voiceprint Extraction

extension PostRecordingPipeline {
    static func updateHostVoiceprint(
        mergedPath: String,
        manager: HostVoiceprintManager
    ) async {
        do {
            let extractor = TrackExtractor()
            let trackCount = try await extractor.audioTrackCount(from: mergedPath)
            guard trackCount >= 2 else {
                Log.info("Voiceprint: skipping — \(trackCount) tracks (need >= 2)", tag: "Pipeline")
                return
            }

            let sampleRate = 16000
            let micSamples = try await extractor.extractTrack(
                at: 1, from: mergedPath, targetSampleRate: Double(sampleRate)
            )
            guard micSamples.count >= sampleRate else {
                Log.info("Voiceprint: skipping — mic track < 1s", tag: "Pipeline")
                return
            }

            let speechSegments = try await findSpeechSegments(
                micSamples, sampleRate: sampleRate
            )
            guard !speechSegments.isEmpty else {
                Log.info("Voiceprint: skipping — no speech in mic track (muted?)", tag: "Pipeline")
                return
            }

            let bestChunks = selectBestSegments(
                speechSegments, samples: micSamples, sampleRate: sampleRate
            )
            guard !bestChunks.isEmpty else {
                Log.info("Voiceprint: skipping — no segments long enough", tag: "Pipeline")
                return
            }

            let embedding = await extractAveragedEmbedding(
                chunks: bestChunks, manager: manager
            )
            guard let embedding else {
                Log.info("Voiceprint: skipping — all extractions failed", tag: "Pipeline")
                return
            }

            manager.updateVoiceprint(with: embedding)
            let count = bestChunks.count
            if let sim = manager.similarity(to: embedding) {
                let simStr = String(format: "%.3f", sim)
                Log.info(
                    "Voiceprint: updated from \(count) segments " +
                    "(recording #\(manager.recordingCount), similarity=\(simStr))",
                    tag: "Pipeline"
                )
            } else {
                Log.info("Voiceprint: initialized from \(count) segments", tag: "Pipeline")
            }
        } catch {
            Log.info("Voiceprint: extraction failed — \(error)", tag: "Pipeline")
        }
    }

    private static func findSpeechSegments(
        _ samples: [Float], sampleRate: Int
    ) async throws -> [VoiceActivityDetector.SegmentMap] {
        let vad = VoiceActivityDetector(threshold: 0.5)
        try await vad.loadModel()
        let (_, segmentMap) = try await vad.filter(
            samples: samples, sampleRate: sampleRate
        )
        return segmentMap
    }

    private static func selectBestSegments(
        _ segments: [VoiceActivityDetector.SegmentMap],
        samples: [Float],
        sampleRate: Int
    ) -> [[Float]] {
        let maxTotalSamples = 30 * sampleRate
        let minSegmentSamples = sampleRate

        struct ScoredSegment {
            let audio: [Float]
            let score: Float
        }

        var scored: [ScoredSegment] = []
        for seg in segments {
            let start = Int(seg.originalStartTime * Double(sampleRate))
            let end = min(Int(seg.originalEndTime * Double(sampleRate)), samples.count)
            guard end - start >= minSegmentSamples else { continue }
            let chunk = Array(samples[start..<end])
            let stats = AudioAnalysis.audioStats(chunk)
            let duration = Float(chunk.count) / Float(sampleRate)
            scored.append(ScoredSegment(audio: chunk, score: duration * stats.rms))
        }

        let sorted = scored.sorted { $0.score > $1.score }
        var result: [[Float]] = []
        var totalSamples = 0

        for seg in sorted {
            if totalSamples + seg.audio.count > maxTotalSamples { continue }
            result.append(seg.audio)
            totalSamples += seg.audio.count
            if result.count >= 5 { break }
        }

        return result
    }

    private static func extractAveragedEmbedding(
        chunks: [[Float]],
        manager: HostVoiceprintManager
    ) async -> [Float]? {
        var embeddings: [[Float]] = []
        for chunk in chunks {
            let clampedChunk = Array(chunk.prefix(HostVoiceprintManager.maxEmbeddingSamples))
            do {
                let emb = try await manager.extractEmbedding(from: clampedChunk)
                embeddings.append(emb)
            } catch {
                Log.info("Voiceprint: segment extraction failed — \(error)", tag: "Pipeline")
            }
        }
        guard !embeddings.isEmpty else { return nil }

        let dim = embeddings[0].count
        var averaged = [Float](repeating: 0, count: dim)
        for emb in embeddings {
            for i in 0..<dim { averaged[i] += emb[i] }
        }
        let n = Float(embeddings.count)
        for i in 0..<dim { averaged[i] /= n }
        return HostVoiceprintManager.l2Normalize(averaged)
    }
}
