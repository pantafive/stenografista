import AppKit
@testable import Stenografista
import Testing

@Test @MainActor func bug_aboutPageLinksToTheWebsiteThatExists() {
    let buttons = descendants(of: AboutViewController().view).compactMap { $0 as? NSButton }

    #expect(buttons.map(\.title) == ["stenografista.com"])
}

@MainActor private func descendants(of view: NSView) -> [NSView] {
    view.subviews.flatMap { [$0] + descendants(of: $0) }
}
