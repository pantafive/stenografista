import AppKit

public final class UnderlineTabControl: NSView {
    // MARK: - Public interface (matches NSSegmentedControl subset)

    var selectedSegment: Int = 0 {
        didSet {
            guard selectedSegment != oldValue else { return }
            updateAppearance()
            sendAction()
        }
    }

    weak var actionTarget: AnyObject?
    var actionSelector: Selector?

    // MARK: - Private

    private var buttons: [NSButton] = []
    private let underline = NSView()
    private var underlineLeading: NSLayoutConstraint?
    private var underlineWidth: NSLayoutConstraint?

    // MARK: - Init

    init(labels: [String], target: AnyObject?, action: Selector?) {
        self.actionTarget = target
        self.actionSelector = action
        super.init(frame: .zero)
        setupButtons(labels: labels)
        setupUnderline()
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("UnderlineTabControl does not support Interface Builder") }

    // MARK: - Setup

    private func setupButtons(labels: [String]) {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 24
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3)
        ])

        for (index, title) in labels.enumerated() {
            let button = NSButton(title: title, target: self, action: #selector(tabClicked(_:)))
            button.bezelStyle = .inline
            button.isBordered = false
            button.tag = index
            button.font = .systemFont(ofSize: 13, weight: .medium)
            button.translatesAutoresizingMaskIntoConstraints = false
            button.contentTintColor = .secondaryLabelColor
            stack.addArrangedSubview(button)
            buttons.append(button)
        }
    }

    private func setupUnderline() {
        underline.wantsLayer = true
        underline.layer?.backgroundColor = BrandColors.accent.cgColor
        underline.layer?.cornerRadius = 1
        underline.translatesAutoresizingMaskIntoConstraints = false
        addSubview(underline)

        let leading = underline.leadingAnchor.constraint(equalTo: leadingAnchor)
        let width = underline.widthAnchor.constraint(equalToConstant: 0)

        NSLayoutConstraint.activate([
            underline.bottomAnchor.constraint(equalTo: bottomAnchor),
            underline.heightAnchor.constraint(equalToConstant: 2),
            leading,
            width
        ])

        underlineLeading = leading
        underlineWidth = width
    }

    // MARK: - State

    private func updateAppearance() {
        for (i, button) in buttons.enumerated() {
            let isActive = i == selectedSegment
            button.contentTintColor = isActive ? .labelColor : .secondaryLabelColor
            button.font = .systemFont(ofSize: 13, weight: isActive ? .semibold : .medium)
        }
        moveUnderline(animated: window != nil)
    }

    private func moveUnderline(animated: Bool) {
        guard selectedSegment < buttons.count else { return }
        let target = buttons[selectedSegment]

        layoutSubtreeIfNeeded()

        let frame = target.convert(target.bounds, to: self)
        underlineLeading?.constant = frame.minX
        underlineWidth?.constant = frame.width

        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                ctx.allowsImplicitAnimation = true
                self.layoutSubtreeIfNeeded()
            }
        }
    }

    override public func layout() {
        super.layout()
        moveUnderline(animated: false)
    }

    // MARK: - Actions

    @objc private func tabClicked(_ sender: NSButton) {
        selectedSegment = sender.tag
    }

    private func sendAction() {
        guard let target = actionTarget, let action = actionSelector else { return }
        NSApp.sendAction(action, to: target, from: self)
    }
}
