import AppKit

final class LibrarySplitView: NSSplitView {
    override var dividerColor: NSColor { Palette.separator }
}

final class LibrarySplitViewController: NSSplitViewController {
    var widthUntilDragged: NSLayoutConstraint?

    override func splitViewWillResizeSubviews(_ notification: Notification) {
        guard widthUntilDragged?.isActive == true, let window = splitView.window, !window.inLiveResize,
              window.currentEvent?.type == .leftMouseDragged,
              notification.userInfo?["NSSplitViewDividerIndex"] != nil else { return }
        widthUntilDragged?.isActive = false
        splitView.setPosition(splitView.arrangedSubviews[0].frame.width, ofDividerAt: 0)
    }
}
