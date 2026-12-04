import Foundation

public struct CallTimelineContext: Sendable {
    public let timeline: CallTimeline
    public let recordingStartMs: Double

    public init(timeline: CallTimeline, recordingStartMs: Double) {
        self.timeline = timeline
        self.recordingStartMs = recordingStartMs
    }

    public static func load(forRecording mergedPath: String) -> Self? {
        guard let meta = RecordingMetadataStore.load(from: PathUtils.metaPath(for: mergedPath)), !meta.isImported,
              let timeline = CallTimeline.load(fromCallFile: CallIdentityMatcher.callFilePath(for: mergedPath))
        else { return nil }
        return Self(timeline: timeline, recordingStartMs: meta.createdAt.timeIntervalSince1970 * 1000)
    }
}

public enum CallTimelineAttribution {
    public static let minCoverage = 0.1
    public static let wordTolerance = 0.3
    public static let minCleanSeconds = 1.0
    public static let regionJoinGap = 3.0
    public static let minRegionSpeech = 5.0
    public static let regionPadding = 1.0
    public static let voiceMatchThreshold: Float = 0.81

    public struct Region: Equatable, Sendable {
        public let start: Double
        public let end: Double

        public func contains(_ word: TranscriptionWord) -> Bool {
            let mid = (word.startTime + word.endTime) / 2
            return mid >= start && mid <= end
        }
    }

    public struct Plan: Equatable, Sendable {
        public let shiftMs: Double
        public let coverage: Double
        public let segments: [DiarizationSegment]
        public let cleanSegments: [DiarizationSegment]
        public let callSpeakers: [String: String]
        public let uncoveredRegions: [Region]

        public var speakerCount: Int { Set(segments.map(\.speakerId)).count }

        public var voiceSeconds: [String: Double] {
            var seconds: [String: Double] = [:]
            for piece in cleanSegments {
                seconds[SpeakerAttribution.readableSpeakerId(piece.speakerId), default: 0] += piece.endTime - piece.startTime
            }
            return seconds
        }
        public var isUsable: Bool { coverage >= CallTimelineAttribution.minCoverage && !segments.isEmpty }

        public func callNames(among labels: [String]) -> [String: String] {
            var names: [String: String] = [:]
            for (id, speaker) in callSpeakers {
                let label = SpeakerAttribution.readableSpeakerId(id)
                if labels.contains(label), let name = CallTimeline.displayName(ofSpeaker: speaker) { names[label] = name }
            }
            return names
        }
    }

    public typealias Diarize = ([Float]) async throws -> Diarized?

    public struct Diarized: Sendable {
        public let segments: [DiarizationSegment]
        public let embeddings: [String: [Float]]?
        public let summary: DiarizationSummary?

        public init(segments: [DiarizationSegment], embeddings: [String: [Float]]?, summary: DiarizationSummary?) {
            self.segments = segments
            self.embeddings = embeddings
            self.summary = summary
        }
    }

    public struct Outcome: Sendable {
        public let labels: [String]
        public let embeddings: [String: [Float]]
        public let callNames: [String: String]
        public let voiceSeconds: [String: Double]
        public let summary: DiarizationSummary?
    }

    private struct Span {
        let speaker: String
        let start: Double
        let end: Double
    }

    public static func plan(
        context: CallTimelineContext,
        systemWords: [TranscriptionWord],
        audioDuration: Double,
        maxShiftMs: Double = 5000,
        stepMs: Double = 100
    ) -> Plan? {
        let remote = context.timeline.segments
            .filter { $0.speaker != CallTimeline.selfSpeaker }
            .map { Span(speaker: $0.speaker,
                        start: ($0.startMs - context.recordingStartMs) / 1000,
                        end: ($0.endMs - context.recordingStartMs) / 1000) }
            .sorted { $0.start < $1.start }
        guard !remote.isEmpty, !systemWords.isEmpty else { return nil }
        let union = mergedIntervals(remote)

        var best = (shift: 0.0, score: -1.0)
        var shiftMs = -maxShiftMs
        while shiftMs <= maxShiftMs {
            let shift = shiftMs / 1000
            var score = 0.0
            for word in systemWords {
                score += overlap(union, word.startTime + shift, word.endTime + shift)
            }
            if score > best.score || (score == best.score && abs(shift) < abs(best.shift)) { best = (shift, score) }
            shiftMs += stepMs
        }

        let covered = systemWords.map { word in
            overlap(union, word.startTime + best.shift - wordTolerance, word.endTime + best.shift + wordTolerance) > 0
        }

        var ids: [String: String] = [:]
        for span in remote where ids[span.speaker] == nil {
            ids[span.speaker] = "SPEAKER_\(ids.count)"
        }
        let segments = remote.compactMap { span -> DiarizationSegment? in
            let start = max(0, span.start - best.shift)
            let end = min(audioDuration, span.end - best.shift)
            guard end > start, let id = ids[span.speaker] else { return nil }
            return DiarizationSegment(speakerId: id, startTime: start, endTime: end)
        }
        return Plan(
            shiftMs: (best.shift * 1000).rounded(),
            coverage: Double(covered.filter { $0 }.count) / Double(systemWords.count),
            segments: segments,
            cleanSegments: cleanPieces(segments),
            callSpeakers: Dictionary(uniqueKeysWithValues: ids.map { ($0.value, $0.key) }),
            uncoveredRegions: regions(words: systemWords, covered: covered, audioDuration: audioDuration)
        )
    }

    public static func label(
        words: [TranscriptionWord],
        plan: Plan,
        samples: [Float],
        sampleRate: Int,
        clusterer: SpeakerClusterer?,
        diarize: Diarize?
    ) async throws -> Outcome {
        var labels = SpeakerAttribution.assignSpeakerLabels(
            words: words, diarizationSegments: SpeakerAttribution.fillDiarizationGaps(plan.segments)
        )
        var embeddings = await clusterer?.speakerCentroids(
            segments: plan.cleanSegments, audioSamples: samples, sampleRate: sampleRate
        ) ?? [:]
        var summary: DiarizationSummary?

        if !plan.uncoveredRegions.isEmpty, let diarize,
           let diarized = try await diarize(masked(samples, keeping: plan.uncoveredRegions, sampleRate: sampleRate)) {
            summary = diarized.summary
            let regionSegments = diarized.segments.filter { seg in
                plan.uncoveredRegions.contains { seg.startTime < $0.end && seg.endTime > $0.start }
            }
            let rename = renaming(regionSegments, embeddings: diarized.embeddings ?? [:],
                                  callEmbeddings: embeddings, firstFreeIndex: plan.speakerCount)
            for (old, new) in rename where embeddings[new] == nil {
                embeddings[new] = diarized.embeddings?[old]
            }
            let relabeled = regionSegments.map {
                DiarizationSegment(speakerId: rename[$0.speakerId] ?? $0.speakerId, startTime: $0.startTime, endTime: $0.endTime)
            }
            let inRegion = words.indices.filter { index in plan.uncoveredRegions.contains { $0.contains(words[index]) } }
            if !relabeled.isEmpty, !inRegion.isEmpty {
                let regionLabels = SpeakerAttribution.assignSpeakerLabels(
                    words: inRegion.map { words[$0] }, diarizationSegments: relabeled
                )
                for (index, label) in zip(inRegion, regionLabels) { labels[index] = label }
            }
        }
        let present = Set(labels)
        return Outcome(labels: labels, embeddings: embeddings,
                       callNames: plan.callNames(among: Array(present)),
                       voiceSeconds: plan.voiceSeconds.filter { present.contains($0.key) }, summary: summary)
    }

    static func regions(words: [TranscriptionWord], covered: [Bool], audioDuration: Double) -> [Region] {
        let uncovered = zip(words, covered).filter { !$0.1 }.map(\.0).sorted { $0.startTime < $1.startTime }
        var groups: [[TranscriptionWord]] = []
        for word in uncovered {
            if let last = groups.last?.last, word.startTime - last.endTime < regionJoinGap {
                groups[groups.count - 1].append(word)
            } else {
                groups.append([word])
            }
        }
        return groups.compactMap { group -> Region? in
            guard let first = group.first, let last = group.last,
                  group.reduce(0, { $0 + $1.endTime - $1.startTime }) >= minRegionSpeech else { return nil }
            return Region(start: max(0, first.startTime - regionPadding), end: min(audioDuration, last.endTime + regionPadding))
        }
    }

    static func masked(_ samples: [Float], keeping regions: [Region], sampleRate: Int) -> [Float] {
        var result = [Float](repeating: 0, count: samples.count)
        for region in regions {
            let start = max(0, Int(region.start * Double(sampleRate)))
            let end = min(samples.count, Int(region.end * Double(sampleRate)))
            if end > start { result.replaceSubrange(start..<end, with: samples[start..<end]) }
        }
        return result
    }

    static func renaming(
        _ segments: [DiarizationSegment],
        embeddings: [String: [Float]],
        callEmbeddings: [String: [Float]],
        firstFreeIndex: Int
    ) -> [String: String] {
        var rename: [String: String] = [:]
        var next = firstFreeIndex
        for segment in segments.sorted(by: { $0.startTime < $1.startTime }) where rename[segment.speakerId] == nil {
            let ranked = embeddings[segment.speakerId].map { voice in
                callEmbeddings
                    .map { (id: $0.key, similarity: cosine(voice, $0.value)) }
                    .sorted { $0.similarity > $1.similarity }
            } ?? []
            let best = ranked.first
            let match = best.flatMap { $0.similarity >= voiceMatchThreshold ? $0.id : nil }
            if let best {
                let runnerUp = ranked.count > 1 ? String(format: "%.3f", ranked[1].similarity) : "-"
                Log.info("Call voice match: \(segment.speakerId) best \(best.id) \(String(format: "%.3f", best.similarity)), " +
                    "next \(runnerUp)", tag: "CallTimeline")
            }
            if let match {
                rename[segment.speakerId] = match
            } else {
                rename[segment.speakerId] = "SPEAKER_\(next)"
                next += 1
            }
        }
        return rename
    }

    static func cosine(_ lhs: [Float], _ rhs: [Float]) -> Float {
        guard lhs.count == rhs.count, !lhs.isEmpty else { return -1 }
        var dot: Float = 0
        var left: Float = 0
        var right: Float = 0
        for index in lhs.indices {
            dot += lhs[index] * rhs[index]
            left += lhs[index] * lhs[index]
            right += rhs[index] * rhs[index]
        }
        return left > 0 && right > 0 ? dot / (left.squareRoot() * right.squareRoot()) : -1
    }

    private static func mergedIntervals(_ spans: [Span]) -> [(start: Double, end: Double)] {
        var result: [(start: Double, end: Double)] = []
        for span in spans {
            if let last = result.last, span.start <= last.end {
                result[result.count - 1].end = max(last.end, span.end)
            } else {
                result.append((span.start, span.end))
            }
        }
        return result
    }

    private static func overlap(_ union: [(start: Double, end: Double)], _ start: Double, _ end: Double) -> Double {
        var low = 0
        var high = union.count
        while low < high {
            let mid = (low + high) / 2
            if union[mid].end <= start { low = mid + 1 } else { high = mid }
        }
        var total = 0.0
        var index = low
        while index < union.count, union[index].start < end {
            total += max(0, min(end, union[index].end) - max(start, union[index].start))
            index += 1
        }
        return total
    }

    static func cleanPieces(_ segments: [DiarizationSegment]) -> [DiarizationSegment] {
        var pieces: [DiarizationSegment] = []
        for segment in segments {
            let others = segments
                .filter { $0.speakerId != segment.speakerId && $0.startTime < segment.endTime && $0.endTime > segment.startTime }
                .sorted { $0.startTime < $1.startTime }
            var cursor = segment.startTime
            for other in others {
                if other.startTime - cursor >= minCleanSeconds {
                    pieces.append(DiarizationSegment(speakerId: segment.speakerId, startTime: cursor, endTime: other.startTime))
                }
                cursor = max(cursor, other.endTime)
            }
            if segment.endTime - cursor >= minCleanSeconds {
                pieces.append(DiarizationSegment(speakerId: segment.speakerId, startTime: cursor, endTime: segment.endTime))
            }
        }
        return pieces
    }
}
