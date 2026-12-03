import AppKit

final class CircleButton: NSButton {
    enum Style {
        case accent
        case neutral
    }

    private let side: CGFloat
    private let style: Style

    init(side: CGFloat, style: Style, symbolPointSize: CGFloat, weight: NSFont.Weight = .bold) {
        self.side = side
        self.style = style
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        title = ""
        isBordered = false
        imagePosition = .imageOnly
        imageScaling = .scaleNone
        symbolConfiguration = NSImage.SymbolConfiguration(pointSize: symbolPointSize, weight: weight)
        contentTintColor = style == .accent ? .white : .secondaryLabelColor
        focusRingType = .none
        translatesAutoresizingMaskIntoConstraints = false
        for orientation in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            setContentHuggingPriority(.required, for: orientation)
            setContentCompressionResistancePriority(.required, for: orientation)
        }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: side),
            heightAnchor.constraint(equalToConstant: side)
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("CircleButton is built in code only")
    }

    override var intrinsicContentSize: NSSize { NSSize(width: side, height: side) }

    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    override var isEnabled: Bool {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let diameter = min(bounds.width, bounds.height)
        let circle = NSRect(x: bounds.midX - diameter / 2, y: bounds.midY - diameter / 2, width: diameter, height: diameter)
        fill.setFill()
        NSBezierPath(ovalIn: circle).fill()
        super.draw(dirtyRect)
    }

    private var fill: NSColor {
        let base = style == .accent ? NSColor.controlAccentColor : Palette.fill2
        if !isEnabled { return base.withSystemEffect(.disabled) }
        if isHighlighted { return base.withSystemEffect(.pressed) }
        return base
    }
}
