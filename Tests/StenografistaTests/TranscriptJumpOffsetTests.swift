import CoreGraphics
@testable import Stenografista
import Testing

@Suite("Transcript jump offset")
struct TranscriptJumpOffsetTests {
    @Test("The header line lands the inset below the visible top")
    func headerSitsBelowTop() {
        #expect(DetailText.jumpOffset(lineTop: 500, inset: 20, documentHeight: 3000, visibleHeight: 600) == 480)
    }

    @Test("An utterance near the top never scrolls above the document start")
    func clampsAtStart() {
        #expect(DetailText.jumpOffset(lineTop: 10, inset: 20, documentHeight: 3000, visibleHeight: 600) == 0)
    }

    @Test("The last utterances stop at the document end")
    func clampsAtEnd() {
        let offset = DetailText.jumpOffset(lineTop: 2900, inset: 20, documentHeight: 3000, visibleHeight: 600, bottomInset: 16)
        #expect(offset == 2416)
    }

    @Test("A document shorter than the view stays at the top")
    func shortDocument() {
        #expect(DetailText.jumpOffset(lineTop: 200, inset: 20, documentHeight: 400, visibleHeight: 600) == 0)
    }
}
