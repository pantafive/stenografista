import Foundation

struct SpeakerSidebar {
    struct Group {
        let personID: UUID?
        let pills: [RecordingManagerWindow.PillModel]
        let isHost: Bool
        var labels: [String] { pills.flatMap(\.transcriptLabels) }
    }

    struct Speech {
        let duration: Double
        let firstStart: Double?
        let firstLabel: String?
    }

    let groups: [Group]
    let segments: [TranscriptSegment]

    init(pills: [RecordingManagerWindow.PillModel], segments: [TranscriptSegment]) {
        self.segments = segments
        var groups: [Group] = []
        for pill in pills {
            let personID = pill.registryId ?? pill.autoMatch?.id
            if !pill.isHost, let personID,
               let index = groups.firstIndex(where: { !$0.isHost && $0.personID == personID }) {
                let previous = groups[index]
                groups[index] = Group(personID: personID, pills: previous.pills + [pill], isHost: false)
            } else {
                groups.append(Group(personID: personID, pills: [pill], isHost: pill.isHost))
            }
        }
        self.groups = groups.sorted { left, right in
            if left.isHost != right.isHost { return left.isHost }
            if (left.personID != nil) != (right.personID != nil) { return left.personID != nil }
            if left.personID == nil, right.personID == nil {
                let lhs = Self.speech(labels: left.labels, segments: segments).duration
                let rhs = Self.speech(labels: right.labels, segments: segments).duration
                if lhs != rhs { return lhs > rhs }
            }
            return left.labels.joined() < right.labels.joined()
        }
    }

    var recognizedCount: Int { groups.filter { !$0.isHost && $0.personID != nil }.count }
    var unnamedCount: Int { groups.filter { !$0.isHost && $0.personID == nil }.reduce(0) { $0 + $1.labels.count } }

    func speech(labels: [String]) -> Speech { Self.speech(labels: labels, segments: segments) }

    static func speech(labels: [String], segments: [TranscriptSegment]) -> Speech {
        let selected = Set(labels)
        let intervals = segments.filter {
            selected.contains(SRTParser.normalizeSpeakerLabel($0.speaker)) && $0.endTime > $0.startTime
        }.sorted { $0.startTime < $1.startTime }
        var duration = 0.0
        var coveredEnd = -Double.infinity
        for segment in intervals {
            duration += max(0, segment.endTime - max(coveredEnd, segment.startTime))
            coveredEnd = max(coveredEnd, segment.endTime)
        }
        return Speech(duration: duration, firstStart: intervals.first?.startTime,
                      firstLabel: intervals.first.map { SRTParser.normalizeSpeakerLabel($0.speaker) })
    }
}
