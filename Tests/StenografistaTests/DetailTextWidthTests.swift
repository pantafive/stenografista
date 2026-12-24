import AppKit
@testable import Stenografista
import Testing

@MainActor
@Suite("The text wraps inside its column")
struct DetailTextWidthTests {
    @Test(arguments: [DetailText.transcriptWidth, DetailText.proseWidth])
    func textFollowsTheWidthOfItsColumn(maxTextWidth: CGFloat) {
        let column = NSView()
        let text = DetailTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        text.textContainer?.widthTracksTextView = false
        text.autoresizingMask = [.width]
        text.maxTextWidth = maxTextWidth
        column.addSubview(text)

        for width in [529, 380, 1193, 528.5, 799, 380] as [CGFloat] {
            column.setFrameSize(NSSize(width: width, height: 600))
            #expect(text.frame.minX == 0)
            #expect(text.frame.width == width)
            #expect(text.textContainer?.containerSize.width == min(width - 72, maxTextWidth))
        }
    }
}
