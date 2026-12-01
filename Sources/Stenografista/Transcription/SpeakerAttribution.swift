import Foundation

public enum SpeakerAttribution {
    private static let nearestSegmentThreshold: Double = 3.0

    public static func assignSpeakerLabels(
        words: [TranscriptionWord],
        diarizationSegments: [DiarizationSegment]
    ) -> [String] {
        return words.map { word in
            var bestSpeaker: String?
            var bestOverlap = 0.0

            for segment in diarizationSegments {
                let overlapStart = max(word.startTime, segment.startTime)
                let overlapEnd = min(word.endTime, segment.endTime)
                let overlap = overlapEnd - overlapStart

                if overlap > bestOverlap {
                    bestOverlap = overlap
                    bestSpeaker = readableSpeakerId(segment.speakerId)
                }
            }

            if let speaker = bestSpeaker {
                return speaker
            }

            let wordMid = (word.startTime + word.endTime) / 2.0
            var nearestDistance = Double.infinity
            var nearestSpeaker = "Unknown"

            for segment in diarizationSegments {
                let distance = max(0, max(segment.startTime - wordMid, wordMid - segment.endTime))
                if distance < nearestDistance {
                    nearestDistance = distance
                    nearestSpeaker = readableSpeakerId(segment.speakerId)
                }
            }

            return nearestDistance <= nearestSegmentThreshold ? nearestSpeaker : "Unknown"
        }
    }

    public static func fillDiarizationGaps(_ segments: [DiarizationSegment]) -> [DiarizationSegment] {
        guard segments.count > 1 else { return segments }

        var result = segments.sorted(by: { $0.startTime < $1.startTime })

        var i = 0
        while i < result.count - 1 {
            let current = result[i]
            let next = result[i + 1]
            let gap = next.startTime - current.endTime

            guard gap > 0, current.speakerId == next.speakerId else {
                i += 1
                continue
            }

            if gap <= 2.0 {
                result[i] = DiarizationSegment(
                    speakerId: current.speakerId,
                    startTime: current.startTime,
                    endTime: next.startTime
                )
                i += 1
            } else if gap <= 5.0 {
                let gapStart = current.endTime
                let gapEnd = next.startTime
                let hasNearbySpeaker = result.contains { seg in
                    seg.speakerId != current.speakerId &&
                    (seg.endTime >= gapStart - 1.0 && seg.startTime <= gapEnd + 1.0)
                }
                if !hasNearbySpeaker {
                    result[i] = DiarizationSegment(
                        speakerId: current.speakerId,
                        startTime: current.startTime,
                        endTime: next.startTime
                    )
                }
                i += 1
            } else {
                i += 1
            }
        }

        return result
    }

    public static func readableSpeakerId(_ rawId: String) -> String {
        if rawId.hasPrefix("SPEAKER_"), let number = Int(rawId.dropFirst(8)) {
            return "S\(number + 1)"
        }
        return rawId
    }
}
