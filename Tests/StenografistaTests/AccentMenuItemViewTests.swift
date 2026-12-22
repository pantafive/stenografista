import AppKit
@testable import Stenografista
import Testing

@Suite("AccentMenuItemView")
@MainActor
struct AccentMenuItemViewTests {
    @Test func rowShowsItsToolTipWhileAnotherAppIsActive() throws {
        let item = NSMenuItem(title: "Stop Manual Recording", action: nil, keyEquivalent: "r")
        item.toolTip = "It keeps recording until you stop it."
        AccentMenuItemView.install(on: item)
        let row = try #require(item.view)
        let window = NSWindow(contentRect: row.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView?.addSubview(row)
        #expect(row.toolTip == "It keeps recording until you stop it.")
        #expect(window.allowsToolTipsWhenApplicationIsInactive)
    }

    @Test func rowDropsTheToolTipWithItsItem() throws {
        let menu = NSMenu()
        let item = NSMenuItem(title: "Stop Manual Recording", action: nil, keyEquivalent: "r")
        item.toolTip = "It keeps recording until you stop it."
        menu.addItem(item)
        AccentMenuItemView.install(on: item)
        item.toolTip = nil
        AccentMenuItemView.refresh(menu)
        #expect(try #require(item.view).toolTip == nil)
    }
}
