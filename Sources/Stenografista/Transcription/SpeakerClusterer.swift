import FluidAudio
import Foundation

public struct ClusterResult: Sendable {
    public let segments: [DiarizationSegment]
    public let speakerEmbeddings: [String: [Float]]

    public init(segments: [DiarizationSegment], speakerEmbeddings: [String: [Float]]) {
        self.segments = segments
        self.speakerEmbeddings = speakerEmbeddings
    }
}

public struct SpeakerClusterer: Sendable {
    private let similarityThreshold: Float

    private static let minSamplesFor16kHz = 16000

    private static let maxSegmentsForCentroid = 30

    public enum Linkage: String, Sendable {
        case single
        case centroidMass
        case complete
    }

    private let linkage: Linkage

    public init(similarityThreshold: Float = 0.78, linkage: Linkage = .single) {
        self.similarityThreshold = similarityThreshold
        self.linkage = linkage
    }

    public func clusterSpeakers(
        segments: [DiarizationSegment],
        audioSamples: [Float],
        sampleRate: Int,
        windowed: Bool = false
    ) async -> ClusterResult {
        let embeddings = await speakerCentroids(segments: segments, audioSamples: audioSamples, sampleRate: sampleRate)
        if windowed {
            let merged = Self(similarityThreshold: similarityThreshold, linkage: .complete)
                .merge(segments: segments, embeddings: embeddings)
            guard Set(merged.segments.map(\.speakerId)).count < Set(segments.map(\.speakerId)).count else {
                return merged
            }
            let finalEmbeddings = await speakerCentroids(
                segments: merged.segments, audioSamples: audioSamples, sampleRate: sampleRate
            )
            return ClusterResult(segments: merged.segments, speakerEmbeddings: finalEmbeddings)
        }
        return merge(segments: segments, embeddings: embeddings)
    }

    public func speakerCentroids(
        segments: [DiarizationSegment],
        audioSamples: [Float],
        sampleRate: Int
    ) async -> [String: [Float]] {
        let grouped = groupBySpeaker(segments)
        guard !grouped.isEmpty else { return [:] }

        let manager: DiarizerManager
        do {
            let models = try await ModelLoadCoordinator.run("wespeaker-cluster") { heartbeat in
                try await DiarizerModels.load(progressHandler: { _ in heartbeat() })
            }
            manager = DiarizerManager()
            manager.initialize(models: models)
        } catch {
            Log.info("Speaker clustering: failed to load embedding model: \(error) — skipping", tag: "SpeakerClusterer")
            return [:]
        }
        defer { manager.cleanup() }

        var embeddings: [String: [Float]] = [:]
        for (speakerId, speakerSegs) in grouped {
            if let centroid = centroidEmbedding(
                segments: speakerSegs, audioSamples: audioSamples,
                sampleRate: sampleRate, manager: manager
            ) {
                embeddings[speakerId] = centroid
            } else {
                Log.info(
                    "Speaker clustering: no usable embedding for \(speakerId) — skipping",
                    tag: "SpeakerClusterer"
                )
            }
        }
        return embeddings
    }

    public func merge(segments: [DiarizationSegment], embeddings: [String: [Float]]) -> ClusterResult {
        let grouped = groupBySpeaker(segments)
        guard !grouped.isEmpty else {
            return ClusterResult(segments: segments, speakerEmbeddings: [:])
        }
        guard embeddings.count >= 2 else {
            Log.info("Speaker clustering: fewer than 2 embeddings extracted — skipping", tag: "SpeakerClusterer")
            return ClusterResult(segments: segments, speakerEmbeddings: embeddings)
        }

        let mergeMap: [String: String]
        switch linkage {
        case .single:
            mergeMap = buildMergeMap(embeddings: embeddings, grouped: grouped)
        case .centroidMass:
            let nodes = embeddings.map { id, centroid in
                let segs = grouped[id] ?? []
                return MergeNode(id: id, centroid: centroid, seconds: segs.reduce(0) { $0 + ($1.endTime - $1.startTime) },
                                 segmentCount: segs.count)
            }
            mergeMap = Self.centroidMassMerges(nodes, threshold: similarityThreshold).map
        case .complete:
            mergeMap = completeLinkMerges(embeddings: embeddings)
        }

        if mergeMap.isEmpty {
            Log.info(
                "Speaker clustering: no speakers similar enough to merge " +
                "(threshold=\(similarityThreshold), \(embeddings.count) speakers)",
                tag: "SpeakerClusterer"
            )
            return ClusterResult(segments: segments, speakerEmbeddings: embeddings)
        }

        let result = segments.map { seg in
            if let newId = mergeMap[seg.speakerId] {
                return DiarizationSegment(
                    speakerId: newId,
                    startTime: seg.startTime,
                    endTime: seg.endTime
                )
            }
            return seg
        }

        let mergedCount = mergeMap.count
        let beforeCount = grouped.count
        let afterCount = Set(result.map { $0.speakerId }).count
        Log.info(
            "Speaker clustering: merged \(mergedCount) speaker(s), " +
            "\(beforeCount) → \(afterCount) unique speakers",
            tag: "SpeakerClusterer"
        )
        for (from, to) in mergeMap.sorted(by: { $0.key < $1.key }) {
            Log.info("  \(from) → \(to)", tag: "SpeakerClusterer")
        }

        return ClusterResult(segments: result, speakerEmbeddings: embeddings)
    }

    // MARK: - Clustering

    private func completeLinkMerges(embeddings: [String: [Float]]) -> [String: String] {
        let nodes = embeddings.sorted { $0.key < $1.key }
        var clusters = nodes.map { [$0.key] }
        var similarities = nodes.map { left in
            nodes.map { right in
                let score = 1 - SpeakerUtilities.cosineDistance(left.value, right.value)
                return score.isFinite ? score : -1
            }
        }
        while clusters.count > 1 {
            var best: (a: Int, b: Int, similarity: Float)?
            for a in clusters.indices {
                for b in (a + 1)..<clusters.count {
                    let score = similarities[a][b]
                    if score >= similarityThreshold, score > (best?.similarity ?? -1) {
                        best = (a, b, score)
                    }
                }
            }
            guard let best else { break }
            for other in clusters.indices {
                let score = min(similarities[best.a][other], similarities[best.b][other])
                similarities[best.a][other] = score
                similarities[other][best.a] = score
            }
            clusters[best.a].append(contentsOf: clusters[best.b])
            clusters.remove(at: best.b)
            similarities.remove(at: best.b)
            for row in similarities.indices { similarities[row].remove(at: best.b) }
        }
        var result: [String: String] = [:]
        for cluster in clusters {
            guard let first = cluster.first else { continue }
            for id in cluster.dropFirst() { result[id] = first }
        }
        return result
    }

    func buildMergeMap(
        embeddings: [String: [Float]],
        grouped: [String: [DiarizationSegment]]
    ) -> [String: String] {
        var parent: [String: String] = [:]
        for id in embeddings.keys { parent[id] = id }

        func find(_ x: String) -> String {
            var x = x
            // parent always contains x (initialised for all keys above)
            // swiftlint:disable:next force_unwrapping
            while parent[x] != x { x = parent[x]! }
            return x
        }

        let speakerIds = Array(embeddings.keys).sorted()
        var pairs: [(a: String, b: String, similarity: Float)] = []
        for i in 0..<speakerIds.count {
            for j in (i + 1)..<speakerIds.count {
                let a = speakerIds[i], b = speakerIds[j]
                // a and b come from embeddings.keys, always present
                // swiftlint:disable:next force_unwrapping
                let distance = SpeakerUtilities.cosineDistance(embeddings[a]!, embeddings[b]!)
                guard distance.isFinite else { continue }
                let similarity = 1.0 - distance
                if similarity >= similarityThreshold {
                    pairs.append((a: a, b: b, similarity: similarity))
                }
            }
        }

        pairs.sort { $0.similarity > $1.similarity }

        let segCounts = grouped.mapValues { $0.count }

        for pair in pairs {
            let rootA = find(pair.a)
            let rootB = find(pair.b)
            guard rootA != rootB else { continue }

            let countA = segCounts[rootA] ?? 0
            let countB = segCounts[rootB] ?? 0
            let simStr = String(format: "%.3f", pair.similarity)
            if countA >= countB {
                parent[rootB] = rootA
                Log.info(
                    "Speaker clustering: merging \(pair.b) into \(pair.a) " +
                    "(similarity=\(simStr))",
                    tag: "SpeakerClusterer"
                )
            } else {
                parent[rootA] = rootB
                Log.info(
                    "Speaker clustering: merging \(pair.a) into \(pair.b) " +
                    "(similarity=\(simStr))",
                    tag: "SpeakerClusterer"
                )
            }
        }

        var mergeMap: [String: String] = [:]
        for id in embeddings.keys {
            let root = find(id)
            if root != id {
                mergeMap[id] = root
            }
        }
        return mergeMap
    }

    public struct MergeNode: Sendable {
        public let id: String
        public let centroid: [Float]
        public let seconds: Double
        public let segmentCount: Int

        public init(id: String, centroid: [Float], seconds: Double, segmentCount: Int) {
            self.id = id
            self.centroid = centroid
            self.seconds = seconds
            self.segmentCount = segmentCount
        }
    }

    public struct MergeStep: Sendable, Equatable {
        public let primary: String
        public let absorbed: String
        public let similarity: Float
    }

    public static func centroidMassMerges(
        _ nodes: [MergeNode], threshold: Float
    ) -> (map: [String: String], steps: [MergeStep]) {
        struct Cluster { var id: String; var centroid: [Float]; var seconds: Double; var segments: Int; var members: [String] }
        var clusters = nodes.sorted { $0.id < $1.id }.map {
            Cluster(id: $0.id, centroid: l2normalized($0.centroid), seconds: $0.seconds, segments: $0.segmentCount, members: [$0.id])
        }
        var steps: [MergeStep] = []
        while clusters.count > 1 {
            var best: (i: Int, j: Int, sim: Float)?
            for i in 0..<clusters.count {
                for j in (i + 1)..<clusters.count {
                    let distance = SpeakerUtilities.cosineDistance(clusters[i].centroid, clusters[j].centroid)
                    guard distance.isFinite else { continue }
                    let sim = 1 - distance
                    if sim >= threshold, sim > (best?.sim ?? -.infinity) { best = (i, j, sim) }
                }
            }
            guard let (i, j, sim) = best else { break }
            let a = clusters[i], b = clusters[j]
            let aFirst = a.segments != b.segments ? a.segments > b.segments
                : (a.seconds != b.seconds ? a.seconds > b.seconds : a.id < b.id)
            let (p, q) = aFirst ? (a, b) : (b, a)
            let wp = Float(max(p.seconds, 0)), wq = Float(max(q.seconds, 0))
            let sum = zip(p.centroid, q.centroid).map { wp * $0 + wq * $1 }
            let merged = Cluster(id: p.id, centroid: l2normalized(sum), seconds: p.seconds + q.seconds,
                                 segments: p.segments + q.segments, members: p.members + q.members)
            steps.append(MergeStep(primary: p.id, absorbed: q.id, similarity: sim))
            clusters.remove(at: j)
            clusters[i] = merged
        }
        var map: [String: String] = [:]
        for c in clusters { for m in c.members where m != c.id { map[m] = c.id } }
        return (map, steps)
    }

    // MARK: - Helpers

    func groupBySpeaker(_ segments: [DiarizationSegment]) -> [String: [DiarizationSegment]] {
        var grouped: [String: [DiarizationSegment]] = [:]
        for segment in segments {
            grouped[segment.speakerId, default: []].append(segment)
        }
        return grouped
    }

    func centroidEmbedding(
        segments: [DiarizationSegment],
        audioSamples: [Float],
        sampleRate: Int,
        manager: DiarizerManager
    ) -> [Float]? {
        let ordered = segments.sorted {
            ($0.endTime - $0.startTime) > ($1.endTime - $1.startTime)
        }
        var sum: [Float] = []
        var count = 0
        for seg in ordered.prefix(Self.maxSegmentsForCentroid) {
            let startSample = Int(seg.startTime * Double(sampleRate))
            let endSample = min(Int(seg.endTime * Double(sampleRate)), audioSamples.count)
            guard endSample > startSample else { continue }
            let chunk = Array(audioSamples[startSample..<endSample].prefix(HostVoiceprintManager.maxEmbeddingSamples))
            guard chunk.count >= Self.minSamplesFor16kHz else { continue }
            guard let emb = try? manager.extractSpeakerEmbedding(from: chunk) else { continue }
            let normalized = Self.l2normalized(emb)
            if sum.isEmpty {
                sum = normalized
            } else if sum.count == normalized.count {
                for i in 0..<sum.count { sum[i] += normalized[i] }
            }
            count += 1
        }
        guard count > 0, !sum.isEmpty else { return nil }
        return Self.l2normalized(sum.map { $0 / Float(count) })
    }

    static func l2normalized(_ v: [Float]) -> [Float] {
        let norm = (v.reduce(0) { $0 + $1 * $1 }).squareRoot()
        return norm > 0 ? v.map { $0 / norm } : v
    }
}
