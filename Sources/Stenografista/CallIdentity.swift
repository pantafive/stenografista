import Foundation

public struct CallSpeechSegment: Equatable, Sendable {
    public let speaker: String
    public let startMs: Double
    public let endMs: Double

    public init(speaker: String, startMs: Double, endMs: Double) {
        self.speaker = speaker
        self.startMs = startMs
        self.endMs = endMs
    }
}

public struct CallTimeline: Equatable, Sendable {
    public static let selfSpeaker = "self:browser-mic"

    public var service: String?
    public var segments: [CallSpeechSegment]

    public init(service: String? = nil, segments: [CallSpeechSegment]) {
        self.service = service
        self.segments = segments
    }

    public static func fromStatus(_ status: [String: Any]) -> Self? {
        guard let timeline = status["timeline"] as? [String: Any] else { return nil }
        var names: [String: String] = [:]
        for speaker in timeline["speakers"] as? [[String: Any]] ?? [] {
            if let key = speaker["key"] as? String, let name = speaker["name"] as? String, !name.isEmpty {
                names[key] = name
            }
        }
        var segments: [CallSpeechSegment] = []
        for seg in timeline["segments"] as? [[String: Any]] ?? [] {
            guard let key = seg["key"] as? String,
                  let start = (seg["startMs"] as? Double),
                  let end = (seg["endMs"] as? Double), end > start else { continue }
            segments.append(CallSpeechSegment(speaker: names[key].map { "name:\($0)" } ?? "key:\(key)",
                                              startMs: start, endMs: end))
        }
        let me = timeline["self"] as? [String: Any]
        for seg in me?["segments"] as? [[String: Any]] ?? [] {
            guard let start = (seg["startMs"] as? Double),
                  let end = (seg["endMs"] as? Double), end > start else { continue }
            segments.append(CallSpeechSegment(speaker: Self.selfSpeaker, startMs: start, endMs: end))
        }
        return Self(service: status["service"] as? String, segments: segments)
    }

    public static func load(fromCallFile path: String) -> Self? {
        guard let data = FileManager.default.contents(atPath: path),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let calls = root["calls"] as? [String: [String: Any]] else { return nil }
        let timelines = calls.keys.sorted().compactMap { calls[$0].flatMap(Self.fromStatus) }
        guard !timelines.isEmpty else { return nil }
        return Self(service: timelines.first?.service, segments: timelines.flatMap(\.segments))
    }

    public static func displayName(ofSpeaker speaker: String) -> String? {
        speaker.hasPrefix("name:") ? String(speaker.dropFirst(5)) : nil
    }
}

public enum CallIdentityMatcher {
    public struct LabelMatch: Equatable, Sendable {
        public let label: String
        public let talkMs: Double
        public let speaker: String?
        public let share: Double
        public let runnerUpShare: Double

        public var name: String? {
            guard let speaker, share >= 0.5, runnerUpShare <= share / 3 else { return nil }
            return CallTimeline.displayName(ofSpeaker: speaker)
        }
    }

    public struct Result: Equatable, Sendable {
        public let shiftMs: Double
        public let labels: [LabelMatch]

        public var names: [String: String] {
            Dictionary(uniqueKeysWithValues: labels.compactMap { m in m.name.map { (m.label, $0) } })
        }
    }

    public static func match(
        transcript: [TranscriptSegment],
        call: CallTimeline,
        recordingStart: Date,
        maxShiftMs: Double = 5000,
        stepMs: Double = 100
    ) -> Result {
        let startMs = recordingStart.timeIntervalSince1970 * 1000
        let hasSelf = call.segments.contains { $0.speaker == CallTimeline.selfSpeaker }
        var app: [(label: String, startMs: Double, endMs: Double)] = []
        for seg in transcript {
            let label = SRTParser.normalizeSpeakerLabel(seg.speaker)
            guard hasSelf || label != "You" else { continue }
            let start: Double = seg.startTime * 1000 + startMs
            let end: Double = seg.endTime * 1000 + startMs
            app.append((label, start, end))
        }
        let ext = call.segments.sorted { $0.startMs < $1.startMs }

        func overlap(_ s: Double, _ e: Double, _ seg: CallSpeechSegment) -> Double {
            max(0, min(e, seg.endMs) - max(s, seg.startMs))
        }
        func overlaps(_ start: Double, _ end: Double, shift: Double, _ body: (CallSpeechSegment, Double) -> Void) {
            let s = start + shift, e = end + shift
            for seg in ext {
                if seg.startMs >= e { break }
                let o = overlap(s, e, seg)
                if o > 0 { body(seg, o) }
            }
        }

        var best = (shift: 0.0, total: -1.0)
        var shift = -maxShiftMs
        while shift <= maxShiftMs {
            var total = 0.0
            for a in app { overlaps(a.startMs, a.endMs, shift: shift) { _, o in total += o } }
            if total > best.total || (total == best.total && abs(shift) < abs(best.shift)) { best = (shift, total) }
            shift += stepMs
        }

        var byLabel: [String: (talk: Double, shares: [String: Double])] = [:]
        for a in app {
            var entry = byLabel[a.label] ?? (0, [:])
            entry.talk += a.endMs - a.startMs
            overlaps(a.startMs, a.endMs, shift: best.shift) { seg, o in entry.shares[seg.speaker, default: 0] += o }
            byLabel[a.label] = entry
        }
        let labels = byLabel.keys.sorted().compactMap { label -> LabelMatch? in
            guard let entry = byLabel[label], label != "You" else { return nil }
            let ranked = entry.shares.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            let talk = max(entry.talk, 1)
            return LabelMatch(
                label: label, talkMs: entry.talk, speaker: ranked.first?.key,
                share: (ranked.first?.value ?? 0) / talk,
                runnerUpShare: ranked.count > 1 ? ranked[1].value / talk : 0
            )
        }
        return Result(shiftMs: best.shift, labels: labels)
    }

    public static func callFilePath(for mergedPath: String) -> String {
        PathUtils.derivedPath(from: mergedPath, suffix: "call", ext: "json")
    }

    @discardableResult
    public static func apply(mergedPath: String) -> Result? {
        let metaPath = PathUtils.metaPath(for: mergedPath)
        guard let meta = RecordingMetadataStore.load(from: metaPath), !meta.isImported else { return nil }
        if meta.speakersFromCall {
            Log.info("Call names: speaker labels already come from the call timeline", tag: "CallIdentity")
            return nil
        }
        guard let call = CallTimeline.load(fromCallFile: callFilePath(for: mergedPath)),
              let transcript = try? SRTParser.parse(contentsOf: PathUtils.transcriptPath(for: mergedPath)) else { return nil }
        let result = match(transcript: transcript.segments, call: call, recordingStart: meta.createdAt)
        let names = result.names
        RecordingMetadataStore.mutateSpeakers(at: metaPath) { speakers in
            for label in Set(speakers.keys).union(names.keys) {
                var entry = speakers[label] ?? RecordingMetadata.SpeakerMeta()
                entry.callName = names[label]
                speakers[label] = entry
            }
        }
        Log.info("Call names: shift \(Int(result.shiftMs)) ms, \(names.count) of \(result.labels.count) labels named", tag: "CallIdentity")
        return result
    }
}
