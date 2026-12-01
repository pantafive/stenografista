import Foundation
@testable import Stenografista
import Testing

// MARK: - SpeakerAttribution.fillDiarizationGaps Tests

@Suite("SpeakerAttribution.fillDiarizationGaps")
struct FillDiarizationGapsTests {
    // MARK: - Same-speaker gap <= 2s fills unconditionally

    @Test func sameSpeakerSmallGap_fills() {
        let segments = [
            DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0.0, endTime: 2.0),
            DiarizationSegment(speakerId: "SPEAKER_00", startTime: 3.5, endTime: 5.0)
        ]
        let result = SpeakerAttribution.fillDiarizationGaps(segments)
        #expect(result.count == 2)
        #expect(result[0].endTime == 3.5)
        #expect(result[0].speakerId == "SPEAKER_00")
    }

    @Test func sameSpeakerGapExactly2s_fills() {
        let segments = [
            DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0.0, endTime: 3.0),
            DiarizationSegment(speakerId: "SPEAKER_00", startTime: 5.0, endTime: 7.0)
        ]
        let result = SpeakerAttribution.fillDiarizationGaps(segments)
        #expect(result[0].endTime == 5.0)
    }

    // MARK: - Medium gap (2-5s) with no competitor fills

    @Test func sameSpeakerMediumGap_noCompetitor_fills() {
        let segments = [
            DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0.0, endTime: 2.0),
            DiarizationSegment(speakerId: "SPEAKER_00", startTime: 5.0, endTime: 7.0)
        ]
        let result = SpeakerAttribution.fillDiarizationGaps(segments)
        #expect(result[0].endTime == 5.0)
    }

    // MARK: - Medium gap (2-5s) with competitor does NOT fill

    @Test func sameSpeakerMediumGap_withCompetitor_doesNotFill() {
        let segments = [
            DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0.0, endTime: 2.0),
            DiarizationSegment(speakerId: "SPEAKER_01", startTime: 3.0, endTime: 4.0),
            DiarizationSegment(speakerId: "SPEAKER_00", startTime: 5.0, endTime: 7.0)
        ]
        let result = SpeakerAttribution.fillDiarizationGaps(segments)
        #expect(result[0].endTime == 2.0)
    }

    // MARK: - Different-speaker gap does NOT fill

    @Test func differentSpeakerGap_doesNotFill() {
        let segments = [
            DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0.0, endTime: 2.0),
            DiarizationSegment(speakerId: "SPEAKER_01", startTime: 3.0, endTime: 5.0)
        ]
        let result = SpeakerAttribution.fillDiarizationGaps(segments)
        #expect(result[0].endTime == 2.0)
        #expect(result[1].startTime == 3.0)
    }

    // MARK: - Edge cases

    @Test func singleSegment_unchanged() {
        let segments = [
            DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0.0, endTime: 5.0)
        ]
        let result = SpeakerAttribution.fillDiarizationGaps(segments)
        #expect(result.count == 1)
        #expect(result[0].endTime == 5.0)
    }

    @Test func emptyInput_returnsEmpty() {
        let result = SpeakerAttribution.fillDiarizationGaps([])
        #expect(result.isEmpty)
    }

    @Test func sameSpeakerLargeGap_doesNotFill() {
        let segments = [
            DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0.0, endTime: 2.0),
            DiarizationSegment(speakerId: "SPEAKER_00", startTime: 8.0, endTime: 10.0)
        ]
        let result = SpeakerAttribution.fillDiarizationGaps(segments)
        #expect(result[0].endTime == 2.0)
    }
}
