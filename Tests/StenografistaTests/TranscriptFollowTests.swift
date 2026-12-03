import AppKit
@testable import Stenografista
import Testing

@Suite("Transcript follows playback")
struct TranscriptFollowTests {
    private let blocks = [
        TranscriptBlock(range: NSRange(location: 0, length: 40), start: 0),
        TranscriptBlock(range: NSRange(location: 40, length: 60), start: 12.5),
        TranscriptBlock(range: NSRange(location: 100, length: 30), start: 30)
    ]

    @Test func playbackTimePicksTheUtteranceBeingSpoken() {
        #expect(DetailText.blockIndex(at: 0, in: blocks) == 0)
        #expect(DetailText.blockIndex(at: 12.49, in: blocks) == 1)
        #expect(DetailText.blockIndex(at: 29, in: blocks) == 1)
        #expect(DetailText.blockIndex(at: 400, in: blocks) == 2)
        #expect(DetailText.blockIndex(at: 5, in: []) == nil)
    }

    @Test func textPositionPicksItsUtterance() {
        #expect(DetailText.blockIndex(containing: 39, in: blocks) == 0)
        #expect(DetailText.blockIndex(containing: 40, in: blocks) == 1)
        #expect(DetailText.blockIndex(containing: 129, in: blocks) == 2)
    }

    @Test func utteranceIsCenteredInTheVisibleText() {
        let offset = DetailText.centerOffset(blockTop: 1000, blockHeight: 100, documentHeight: 4000, visibleHeight: 616,
                                             bottomInset: 16)
        #expect(offset == 750)
    }

    @Test func longUtteranceShowsItsBeginning() {
        let offset = DetailText.centerOffset(blockTop: 1000, blockHeight: 900, documentHeight: 4000, visibleHeight: 600)
        #expect(offset == 1000 - DetailText.jumpInset)
    }

    @Test func centeringStopsAtDocumentEdges() {
        #expect(DetailText.centerOffset(blockTop: 50, blockHeight: 60, documentHeight: 4000, visibleHeight: 600) == 0)
        #expect(DetailText.centerOffset(blockTop: 3950, blockHeight: 40, documentHeight: 4000, visibleHeight: 600) == 3400)
    }

    @Test func transcriptListsOneBlockPerUtterance() {
        let segments = [
            TranscriptSegment(speaker: "Speaker 1", startTime: 1, endTime: 4, text: "First.", words: []),
            TranscriptSegment(speaker: "Speaker 2", startTime: 5, endTime: 9, text: "Second.", words: [])
        ]
        let content = DetailText.transcript(segments, names: nil, colors: nil)
        #expect(content.blocks.map(\.start) == [1, 5])
        #expect(content.blocks[0].range.location == 0)
        #expect(content.blocks[1].range.location == content.blocks[0].range.length)
        let second = content.text.attributedSubstring(from: NSRange(
            location: content.blocks[1].range.location, length: content.text.length - content.blocks[1].range.location))
        #expect(second.string.hasSuffix("Second."))
    }
}
