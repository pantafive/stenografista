import AppKit

protocol StatusItemActions: AnyObject {
    func statusController(_ item: StatusItemController, perform action: SidebarStatus.Action, from sender: NSView)
}

final class StatusItemController {
    let view = StatusItemView()
    weak var actions: StatusItemActions?
    var titleForPath: ((String) -> String?)? {
        didSet { render() }
    }

    private(set) var state: AppState?
    private var consentAppName: String?
    private var recordingStartedAt: Date?
    private var timer: Timer?

    init(actions: StatusItemActions?) {
        self.actions = actions
        view.onAction = { [weak self] action, sender in
            guard let self else { return }
            self.actions?.statusController(self, perform: action, from: sender)
        }
        render()
    }

    deinit {
        timer?.invalidate()
    }

    var errors: [AppError] { state?.errors ?? [] }

    func update(state: AppState?, consentAppName: String?, recordingStartedAt: Date?) {
        self.state = state
        self.consentAppName = consentAppName
        self.recordingStartedAt = recordingStartedAt
        render()
    }

    private func render() {
        let elapsed = recordingStartedAt.map { Date().timeIntervalSince($0) }
        let title = state?.processingPath.flatMap { titleForPath?($0) }
        view.apply(SidebarStatus.make(state, consentAppName: consentAppName, elapsed: elapsed, processingTitle: title))
        let ticking = recordingStartedAt != nil
        if ticking, timer == nil {
            let tick = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.render() }
            RunLoop.main.add(tick, forMode: .common)
            timer = tick
        } else if !ticking {
            timer?.invalidate()
            timer = nil
        }
    }
}

final class StatusItemView: NSView {
    var onAction: ((SidebarStatus.Action, NSView) -> Void)?

    enum LayoutMode: Equatable {
        case full, reduced, compact, minimal
    }

    var availableWidth: CGFloat = .greatestFiniteMagnitude {
        didSet { if availableWidth != oldValue { applyLayoutMode(force: true) } }
    }

    weak var hostWindow: NSWindow?
    var companions: [NSView] = []

    private(set) var mode = LayoutMode.full
    var isCompact: Bool { mode == .compact || mode == .minimal }
    private var widthConstraint: NSLayoutConstraint?
    private var leadingConstraint: NSLayoutConstraint?
    private var fitScheduled = false
    private var popoverTitle: NSTextField?
    private var popoverDetail: NSTextField?
    private var popoverActions: [SidebarStatus.Action] = []
    private let dot = NSView()
    private let dotCore = CALayer()
    private let marker = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let badgeLabel = NSTextField(labelWithString: "")
    private let progress = ThinProgressView()
    private let buttonRow = NSStackView()
    private let row = NSStackView()
    private var status = SidebarStatus.starting
    private var popover: NSPopover?
    private var hoverArea: NSTrackingArea?
    private var isHovered = false {
        didSet { needsDisplay = true }
    }

    private static let height: CGFloat = 30

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        build()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("StatusItemView is built in code only")
    }

    override var wantsUpdateLayer: Bool { true }

    private func build() {
        wantsLayer = true
        layer?.cornerRadius = Self.height / 2
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.group)

        dot.wantsLayer = true
        dot.layer?.cornerRadius = 6
        dotCore.cornerRadius = 3.5
        dotCore.frame = CGRect(x: 2.5, y: 2.5, width: 7, height: 7)
        dot.layer?.addSublayer(dotCore)
        marker.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        marker.contentTintColor = .controlAccentColor

        titleLabel.font = .systemFont(ofSize: NSFont.systemFontSize)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        badgeLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        badgeLabel.textColor = .secondaryLabelColor
        badgeLabel.setContentHuggingPriority(.required, for: .horizontal)

        buttonRow.orientation = .horizontal
        buttonRow.spacing = 4

        row.setViews([dot, marker, titleLabel, badgeLabel, progress, buttonRow], in: .leading)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 7
        row.setCustomSpacing(8, after: badgeLabel)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        let width = widthAnchor.constraint(equalToConstant: 100)
        widthConstraint = width
        let leading = row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10)
        leadingConstraint = leading
        NSLayoutConstraint.activate([
            width,
            leading,
            heightAnchor.constraint(equalToConstant: Self.height),
            dot.widthAnchor.constraint(equalToConstant: 12),
            dot.heightAnchor.constraint(equalToConstant: 12),
            progress.widthAnchor.constraint(equalToConstant: 64),
            progress.heightAnchor.constraint(equalToConstant: 3),
            row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            row.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    func apply(_ status: SidebarStatus) {
        let rebuildButtons = status.inlineActions != self.status.inlineActions || status.prominent != self.status.prominent
        self.status = status
        if rebuildButtons {
            buttonRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
            for action in status.inlineActions { buttonRow.addArrangedSubview(makeButton(action, size: .small)) }
        }
        for case let button as NSButton in buttonRow.arrangedSubviews where button.tag == Self.tag(.stop) {
            button.isEnabled = status.stopEnabled
        }
        applyProgress(status.progress)
        applyLayoutMode()
        toolTip = [status.title == status.itemTitle ? nil : status.title, status.detail].compactMap { $0 }.joined(separator: "\n")
        setAccessibilityLabel([status.title, status.detail].compactMap { $0 }.joined(separator: ", "))
        needsDisplay = true
        if popover?.isShown == true { refreshPopover() }
    }

    private var titleFont: NSFont {
        .systemFont(ofSize: NSFont.systemFontSize, weight: status.tone == .listening || status.tone == .neutral ? .regular : .semibold)
    }

    private func visibleActions(_ mode: LayoutMode) -> [SidebarStatus.Action] {
        switch mode {
        case .full: return status.inlineActions
        case .reduced: return status.inlineActions.filter { $0 != .discard }
        case .compact, .minimal: return status.primary.map { [$0] } ?? []
        }
    }

    private var candidateModes: [LayoutMode] {
        let actions = status.inlineActions
        var modes: [LayoutMode] = [.full]
        if actions.contains(.discard), actions.count > 1 { modes.append(.reduced) }
        modes.append(.compact)
        if status.showsText, status.primary != nil { modes.append(.minimal) }
        return modes
    }

    private func configure(_ mode: LayoutMode) {
        let compact = mode == .compact || mode == .minimal
        titleLabel.stringValue = compact ? status.compactTitle : status.itemTitle
        titleLabel.font = titleFont
        titleLabel.isHidden = !status.showsText || mode == .minimal
        badgeLabel.stringValue = status.badge ?? ""
        badgeLabel.isHidden = compact || !status.showsText || status.badge == nil
        progress.isHidden = compact || status.progress == nil
        let shown = visibleActions(mode)
        for case let button as NSButton in buttonRow.arrangedSubviews {
            button.isHidden = !shown.contains { Self.tag($0) == button.tag }
        }
        buttonRow.isHidden = shown.isEmpty
        row.edgeInsets.right = buttonRow.isHidden ? 6 : 0
        leadingConstraint?.constant = status.showsText ? 10 : 4
    }

    private func measuredWidth() -> CGFloat {
        ceil(row.fittingSize.width) + 14
    }

    var shownTitle: String { titleLabel.stringValue }
    var shownActions: [SidebarStatus.Action] { visibleActions(mode) }

    func scheduleFit() {
        guard !fitScheduled else { return }
        fitScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.fitScheduled = false
            self?.applyLayoutMode(force: true)
        }
    }

    private var toolbarHost: NSView? {
        guard let host = hostWindow, host.toolbar?.isVisible == true else { return nil }
        return host.contentView?.superview
    }

    private func applyLayoutMode(force: Bool = false) {
        let symbol: String? = status.tone == .warning || status.tone == .danger ? "exclamationmark.triangle" : nil
        marker.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        marker.isHidden = symbol == nil || !status.showsText
        dot.isHidden = symbol != nil || !status.showsText
        titleLabel.textColor = status.tone == .listening || status.tone == .neutral ? .secondaryLabelColor : .labelColor
        let host = toolbarHost
        let candidates = candidateModes
        if !force, host != nil, isShownInToolbar, candidates.contains(mode) {
            configure(mode)
            let width = measuredWidth()
            if width == widthConstraint?.constant, width <= availableWidth {
                needsLayout = true
                return
            }
        }
        var chosen = LayoutMode.compact
        var width: CGFloat = 0
        for candidate in candidates {
            configure(candidate)
            width = measuredWidth()
            chosen = candidate
            guard width <= availableWidth else { continue }
            guard let host else { break }
            setWidth(width)
            host.layoutSubtreeIfNeeded()
            if isShownInToolbar { break }
        }
        mode = chosen
        setWidth(width)
        needsLayout = true
    }

    private var isShownInToolbar: Bool {
        window != nil && companions.allSatisfy { $0.window != nil }
    }

    private func setWidth(_ width: CGFloat) {
        guard widthConstraint?.constant != width else { return }
        widthConstraint?.constant = width
        superview?.needsLayout = true
    }

    private func applyProgress(_ value: SidebarStatus.Progress?) {
        switch value {
        case .none:
            progress.isAnimating = false
        case .indeterminate:
            progress.fraction = nil
            progress.isAnimating = true
        case .fraction(let fraction):
            progress.isAnimating = false
            progress.fraction = fraction
        }
    }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = isHovered ? Palette.fill.cgColor : NSColor.clear.cgColor
            let dotColor: NSColor
            switch status.tone {
            case .listening: dotColor = .systemGreen
            case .prompt: dotColor = .controlAccentColor
            case .neutral: dotColor = .tertiaryLabelColor
            default: dotColor = BrandColors.recording
            }
            dotCore.backgroundColor = dotColor.cgColor
            dot.layer?.backgroundColor = dotColor.withAlphaComponent(0.2).cgColor
        }
    }

    override func mouseDown(with _: NSEvent) {
        showPopover()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with _: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with _: NSEvent) {
        isHovered = false
    }

    func showPopover() {
        guard window != nil else { return }
        let controller = NSViewController()
        controller.view = popoverContent()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        popover.show(relativeTo: bounds, of: self, preferredEdge: .minY)
        self.popover = popover
    }

    static let popoverWidth: CGFloat = 280
    private static let popoverInset: CGFloat = 16

    private var popoverText: (title: String, detail: String?) {
        if let detail = status.detail, detail == status.badge {
            return ("\(status.title) \u{00B7} \(detail)", nil)
        }
        return (status.title, status.detail)
    }

    private func refreshPopover() {
        let text = popoverText
        guard status.actions == popoverActions, (text.detail == nil) == (popoverDetail == nil),
              let title = popoverTitle else {
            popover?.contentViewController?.view = popoverContent()
            return
        }
        title.stringValue = text.title
        popoverDetail?.stringValue = text.detail ?? ""
        for case let button as NSButton in popoverButtons where button.tag == Self.tag(.stop) {
            button.isEnabled = status.stopEnabled
        }
    }

    private var popoverButtons: [NSView] {
        (popover?.contentViewController?.view as? NSStackView)?.arrangedSubviews
            .compactMap { $0 as? NSStackView }.flatMap(\.arrangedSubviews) ?? []
    }

    func popoverContent() -> NSView {
        let text = popoverText
        let textWidth = Self.popoverWidth - 2 * Self.popoverInset
        let title = NSTextField(wrappingLabelWithString: text.title)
        title.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        title.preferredMaxLayoutWidth = textWidth
        popoverTitle = title
        var views: [NSView] = [title]
        popoverDetail = nil
        if let detail = text.detail {
            let label = NSTextField(wrappingLabelWithString: detail)
            label.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            label.textColor = .secondaryLabelColor
            label.maximumNumberOfLines = 0
            label.preferredMaxLayoutWidth = textWidth
            popoverDetail = label
            views.append(label)
        }
        popoverActions = status.actions
        if !status.actions.isEmpty {
            let ordered = status.actions.filter { $0 != status.prominent } + status.actions.filter { $0 == status.prominent }
            let buttons = NSStackView(views: ordered.map { makeButton($0, size: .regular, inPopover: true) })
            buttons.spacing = 8
            for case let button as NSButton in buttons.arrangedSubviews where button.tag == Self.tag(.stop) {
                button.isEnabled = status.stopEnabled
            }
            views.append(buttons)
        }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        if views.count > 1 { stack.setCustomSpacing(14, after: views[views.count - 2]) }
        let inset = Self.popoverInset
        stack.edgeInsets = NSEdgeInsets(top: inset - 2, left: inset, bottom: inset, right: inset)
        for view in views where !(view is NSStackView) {
            view.widthAnchor.constraint(equalToConstant: textWidth).isActive = true
        }
        stack.widthAnchor.constraint(equalToConstant: Self.popoverWidth).isActive = true
        return stack
    }

    private func makeButton(_ action: SidebarStatus.Action, size: NSControl.ControlSize, inPopover: Bool = false) -> NSButton {
        let button = NSButton(title: Self.title(action), target: self, action: #selector(tapped(_:)))
        button.bezelStyle = .push
        button.controlSize = size
        button.font = .systemFont(ofSize: NSFont.systemFontSize(for: size))
        button.tag = Self.tag(action)
        let glyph = NSImage.SymbolConfiguration(pointSize: size == .small ? 9 : 11, weight: .semibold)
        if action == .stop {
            button.image = NSImage(systemSymbolName: "stop.fill", accessibilityDescription: nil)?.withSymbolConfiguration(glyph)
            button.imagePosition = .imageLeading
        }
        if action == .recordNow {
            button.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: nil)
            button.imagePosition = .imageLeading
            button.contentTintColor = BrandColors.recording
        }
        if action == .discard {
            button.image = NSImage(systemSymbolName: "trash", accessibilityDescription: "Discard recording")?
                .withSymbolConfiguration(glyph)
            button.imagePosition = size == .small ? .imageOnly : .imageLeading
            button.title = size == .small ? "" : "Discard"
            button.toolTip = "Discard Recording"
        }
        if action == status.prominent {
            if inPopover { button.keyEquivalent = "\r" } else { button.bezelColor = .controlAccentColor }
        }
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }

    @objc private func tapped(_ sender: NSButton) {
        guard let action = status.actions.first(where: { Self.tag($0) == sender.tag }) else { return }
        popover?.close()
        onAction?(action, self)
    }

    static func title(_ action: SidebarStatus.Action) -> String {
        switch action {
        case .recordNow, .record: return "Record"
        case .ignore: return "Ignore"
        case .stop: return "Stop"
        case .discard: return ""
        case .openPrivacySettings: return "Open System Settings"
        case .showErrors: return "Details\u{2026}"
        case .dismissNotice: return "OK"
        }
    }

    private static func tag(_ action: SidebarStatus.Action) -> Int {
        switch action {
        case .recordNow: return 1
        case .record: return 2
        case .ignore: return 3
        case .stop: return 4
        case .discard: return 5
        case .openPrivacySettings: return 6
        case .showErrors: return 7
        case .dismissNotice: return 8
        }
    }
}
