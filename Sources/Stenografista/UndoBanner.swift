import AppKit

final class UndoBanner: NSVisualEffectView {
    static let duration: TimeInterval = 10

    private let message = NSTextField(labelWithString: "")
    private let undoButton = NSButton(title: "Undo", target: nil, action: nil)
    private let track = NSView()
    private let bar = NSView()
    private var barWidth: NSLayoutConstraint?
    private var hideWork: DispatchWorkItem?
    private var onUndo: (() -> Void)?

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        material = .popover
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = Palette.glassEdge.cgColor
        isHidden = true
        setAccessibilityRole(.group)
        setAccessibilityLabel("Undo")

        message.font = .systemFont(ofSize: 13)
        message.lineBreakMode = .byTruncatingTail
        message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        undoButton.target = self
        undoButton.action = #selector(undoClicked)
        undoButton.bezelStyle = .push
        undoButton.controlSize = .regular
        undoButton.bezelColor = BrandColors.accent
        undoButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        track.wantsLayer = true
        track.layer?.backgroundColor = Palette.fill.cgColor
        bar.wantsLayer = true
        bar.layer?.backgroundColor = Palette.accent.cgColor

        for view in [message, undoButton, track] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        bar.translatesAutoresizingMaskIntoConstraints = false
        track.addSubview(bar)
        let width = bar.widthAnchor.constraint(equalToConstant: 0)
        barWidth = width
        NSLayoutConstraint.activate([
            message.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.large),
            message.centerYAnchor.constraint(equalTo: undoButton.centerYAnchor),
            undoButton.leadingAnchor.constraint(equalTo: message.trailingAnchor, constant: Spacing.medium),
            undoButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.medium),
            undoButton.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.small + 2),
            undoButton.bottomAnchor.constraint(equalTo: track.topAnchor, constant: -(Spacing.small + 1)),
            track.leadingAnchor.constraint(equalTo: leadingAnchor),
            track.trailingAnchor.constraint(equalTo: trailingAnchor),
            track.bottomAnchor.constraint(equalTo: bottomAnchor),
            track.heightAnchor.constraint(equalToConstant: 3),
            bar.leadingAnchor.constraint(equalTo: track.leadingAnchor),
            bar.topAnchor.constraint(equalTo: track.topAnchor),
            bar.bottomAnchor.constraint(equalTo: track.bottomAnchor),
            width
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = Palette.glassEdge.cgColor
            track.layer?.backgroundColor = Palette.fill.cgColor
            bar.layer?.backgroundColor = Palette.accent.cgColor
        }
    }

    func show(_ text: String, onUndo: @escaping () -> Void) {
        self.onUndo = onUndo
        message.stringValue = text
        message.toolTip = text
        hideWork?.cancel()
        isHidden = false
        alphaValue = 1
        superview?.layoutSubtreeIfNeeded()
        barWidth?.constant = track.bounds.width
        layoutSubtreeIfNeeded()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.duration
            context.timingFunction = CAMediaTimingFunction(name: .linear)
            context.allowsImplicitAnimation = true
            barWidth?.animator().constant = 0
        }
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.duration, execute: work)
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    func hide() {
        hideWork?.cancel()
        hideWork = nil
        onUndo = nil
        isHidden = true
    }

    @objc private func undoClicked() {
        let action = onUndo
        hide()
        action?()
    }
}
