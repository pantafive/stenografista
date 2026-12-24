import AppKit
@testable import Stenografista
import Testing

@Test @MainActor func bug_aboutPageLinksToTheWebsiteThatExists() {
    let buttons = descendants(of: AboutViewController().view).compactMap { $0 as? NSButton }

    #expect(buttons.map(\.title) == ["stenografista.com"])
}

@Test @MainActor func acknowledgmentsWrapInsideTheirColumn() throws {
    let text = try #require(descendants(of: AboutViewController().view).compactMap { $0 as? NSTextView }.first)
    let column = NSView()
    text.setFrameSize(NSSize(width: 400, height: 200))
    column.addSubview(text)

    for width in [470, 320, 900] as [CGFloat] {
        column.setFrameSize(NSSize(width: width, height: 300))
        #expect(text.frame.width == width)
    }
}

@MainActor private func descendants(of view: NSView) -> [NSView] {
    view.subviews.flatMap { [$0] + descendants(of: $0) }
}
