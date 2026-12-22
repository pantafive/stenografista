import AppKit

final class AccentMenuItemView: NSView {
    private static let rowHeight: CGFloat = 24
    private static let iconInset: CGFloat = 14
    private static let iconSize: CGFloat = 16
    private static let textInset: CGFloat = 38
    private static let trailingInset: CGFloat = 16
    private static let highlightInset: CGFloat = 5
    private static let shortcutGap: CGFloat = 24
    private static let verticalPadding: CGFloat = 4

    private var symbol: String?
    private var tint: NSColor?

    static func install(on item: NSMenuItem, symbol: String? = nil, tint: NSColor? = nil) {
        let view = AccentMenuItemView(frame: .zero)
        view.symbol = symbol
        view.tint = tint
        view.autoresizingMask = .width
        item.view = view
        view.resize()
    }

    static func refresh(_ menu: NSMenu) {
        for item in menu.items {
            (item.view as? AccentMenuItemView)?.resize()
        }
    }

    private var item: NSMenuItem? { enclosingMenuItem }

    private var isActive: Bool { item?.isHighlighted == true && item?.isEnabled == true }

    override var acceptsFirstResponder: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.allowsToolTipsWhenApplicationIsInactive = true
        resize()
    }

    func resize() {
        guard let item else { return }
        let text = title(item).size()
        var width = Self.textInset + Self.trailingInset + text.width
        let shortcut = Self.shortcut(item)
        if !shortcut.isEmpty {
            width += Self.shortcutGap + attributed(shortcut, color: .secondaryLabelColor).size().width
        }
        let height = max(Self.rowHeight, ceil(text.height) + Self.verticalPadding * 2)
        setFrameSize(NSSize(width: max(frame.width, ceil(width)), height: height))
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(item.attributedTitle?.string ?? item.title)
        if toolTip != item.toolTip { toolTip = item.toolTip }
        needsDisplay = true
    }

    override func draw(_: NSRect) {
        guard let item else { return }
        if isActive {
            let rect = bounds.insetBy(dx: Self.highlightInset, dy: 0)
            Self.accent.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
        }
        let text = title(item)
        let y = (bounds.height - text.size().height) / 2
        text.draw(at: NSPoint(x: Self.textInset, y: y))
        drawIcon(item, centerY: bounds.height - y - Self.firstLineHeight(text) / 2)
        let shortcut = Self.shortcut(item)
        guard !shortcut.isEmpty else { return }
        let keys = attributed(shortcut, color: isActive ? .white : .secondaryLabelColor)
        keys.draw(at: NSPoint(x: bounds.width - Self.trailingInset - keys.size().width, y: y))
    }

    private func drawIcon(_ item: NSMenuItem, centerY: CGFloat) {
        let image: NSImage?
        if let symbol {
            let color: NSColor = isActive ? .white : !item.isEnabled ? .tertiaryLabelColor : tint ?? .secondaryLabelColor
            let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
                .applying(.init(paletteColors: [color]))
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        } else {
            image = item.image
        }
        guard let image else { return }
        let size = image.size
        let origin = NSPoint(x: Self.iconInset + (Self.iconSize - size.width) / 2, y: centerY - size.height / 2)
        let pixelAligned: AlignmentOptions = [.alignMinXNearest, .alignMinYNearest, .alignWidthNearest, .alignHeightNearest]
        image.draw(in: backingAlignedRect(NSRect(origin: origin, size: size), options: pixelAligned))
    }

    override func mouseUp(with _: NSEvent) {
        guard let item, item.isEnabled, let menu = item.menu else { return }
        let index = menu.index(of: item)
        menu.cancelTracking()
        menu.performActionForItem(at: index)
    }

    private func title(_ item: NSMenuItem) -> NSAttributedString {
        if let rich = item.attributedTitle, rich.length > 0 { return rich }
        let color: NSColor = !item.isEnabled ? .disabledControlTextColor : isActive ? .white : .labelColor
        return attributed(item.title, color: color)
    }

    private func attributed(_ string: String, color: NSColor) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.font: NSFont.menuFont(ofSize: 13), .foregroundColor: color])
    }

    private static func firstLineHeight(_ text: NSAttributedString) -> CGFloat {
        let font = text.length > 0 ? text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont : nil
        let line = font ?? NSFont.menuFont(ofSize: 13)
        return ceil(line.ascender - line.descender + line.leading)
    }

    private static var accent: NSColor { NSColor(named: "AccentColor") ?? BrandColors.accent }

    private static func shortcut(_ item: NSMenuItem) -> String {
        guard !item.keyEquivalent.isEmpty else { return "" }
        let mask = item.keyEquivalentModifierMask
        var keys = ""
        if mask.contains(.control) { keys += "\u{2303}" }
        if mask.contains(.option) { keys += "\u{2325}" }
        if mask.contains(.shift) { keys += "\u{21E7}" }
        if mask.contains(.command) { keys += "\u{2318}" }
        return keys + item.keyEquivalent.uppercased()
    }
}
