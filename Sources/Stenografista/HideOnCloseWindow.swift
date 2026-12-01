import AppKit

public final class HideOnCloseWindow: NSWindow {
    public static let activeSpaceBehavior: NSWindow.CollectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]

    override public init(contentRect: NSRect, styleMask: NSWindow.StyleMask,
                         backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
        collectionBehavior = Self.activeSpaceBehavior
    }

    override public func close() {
        delegate?.windowWillClose?(Notification(name: NSWindow.willCloseNotification, object: self))
        orderOut(nil)
    }

    override public func performClose(_: Any?) {
        delegate?.windowWillClose?(Notification(name: NSWindow.willCloseNotification, object: self))
        orderOut(nil)
    }

    public func reallyClose() {
        super.close()
    }
}
