import AppKit

protocol HomeActions: AnyObject {
    func homeStartRecording()
    func homeStopRecording()
    func homeDiscardRecording()
    func homeIgnoreCall()
    func homeCheckForUpdates()
    func homeShowError(_ error: AppError)
    func homeOpenPrivacySettings()
}

final class HomeViewController: NSObject {
    private static let columnWidth: CGFloat = 408
    static let recentCount = 3

    var onOpenRecording: ((String) -> Void)?

    private weak var actions: HomeActions?

    private var presentation = AppControlPresentation.starting
    private var errors: [AppError] = []
    private var recordingStartedAt: Date?
    private var updateTitle: String?
    private var recent: [RecordingItem] = []
    private var elapsedTimer: Timer?

    private var content: NSView?

    var view: NSView {
        if let content { return content }
        let built = buildContent()
        content = built
        render()
        return built
    }

    private let statusLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let primaryButton = HomePrimaryButton()
    var onImportMedia: (() -> Void)?
    var isImportingMedia = false {
        didSet { render() }
    }
    private let secondaryButton = HomePrimaryButton()
    private let decisionLabel = NSTextField(wrappingLabelWithString: "")
    private let errorStack = NSStackView()
    private let recentStack = NSStackView()
    private let updatesButton = NSButton(title: "", target: nil, action: nil)

    init(actions: HomeActions) {
        self.actions = actions
        super.init()
    }

    deinit {
        elapsedTimer?.invalidate()
    }

    /// Main thread only.
    func update(presentation: AppControlPresentation, errors: [AppError], recordingStartedAt: Date?) {
        self.presentation = presentation
        self.errors = errors
        self.recordingStartedAt = recordingStartedAt
        render()
    }

    func setUpdateTitle(_ title: String?) {
        updateTitle = title
        render()
    }

    func setRecent(_ items: [RecordingItem]) {
        recent = items
        renderRecent()
    }

    // MARK: - Construction

    private func buildContent() -> NSView {
        configureControls()

        let icon = NSImageView()
        icon.image = NSImage(named: NSImage.applicationIconName)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 72).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 72).isActive = true

        let actionsRow = NSStackView(views: [primaryButton, secondaryButton])
        actionsRow.orientation = .horizontal
        actionsRow.distribution = .fillEqually
        actionsRow.alignment = .centerY
        actionsRow.spacing = Spacing.medium

        let column = NSStackView(views: [
            icon, statusLabel, detailLabel, actionsRow, decisionLabel, errorStack, recentStack
        ])
        column.orientation = .vertical
        column.alignment = .centerX
        column.spacing = Spacing.medium
        column.setCustomSpacing(Spacing.large, after: icon)
        column.setCustomSpacing(Spacing.xsmall, after: statusLabel)
        column.setCustomSpacing(Spacing.xlarge, after: detailLabel)
        column.translatesAutoresizingMaskIntoConstraints = false
        column.setCustomSpacing(Spacing.xxlarge, after: errorStack)
        column.setCustomSpacing(Spacing.xxlarge, after: decisionLabel)
        column.setCustomSpacing(Spacing.xxlarge, after: actionsRow)
        for row in [actionsRow, detailLabel, decisionLabel, errorStack, recentStack] as [NSView] {
            row.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }

        let footer = buildFooter()
        footer.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(column)
        content.addSubview(footer)
        NSLayoutConstraint.activate([
            column.widthAnchor.constraint(equalToConstant: Self.columnWidth),
            column.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            column.centerYAnchor.constraint(equalTo: content.centerYAnchor, constant: -Spacing.xxlarge),
            footer.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -Spacing.large)
        ])
        return content
    }

    private func configureControls() {
        statusLabel.font = NSFont.systemFont(ofSize: 20, weight: .semibold)
        statusLabel.alignment = .center
        statusLabel.lineBreakMode = .byTruncatingTail

        detailLabel.font = Typography.control
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.alignment = .center

        primaryButton.target = self
        primaryButton.action = #selector(primaryTapped)

        secondaryButton.target = self
        secondaryButton.action = #selector(secondaryTapped)

        decisionLabel.font = Typography.footer
        decisionLabel.textColor = .secondaryLabelColor
        decisionLabel.alignment = .center

        errorStack.orientation = .vertical
        errorStack.alignment = .centerX
        errorStack.spacing = Spacing.xsmall

        recentStack.orientation = .vertical
        recentStack.alignment = .leading
        recentStack.spacing = 0
    }

    private func buildFooter() -> NSView {
        updatesButton.target = self
        updatesButton.action = #selector(updatesTapped)
        styleLink(updatesButton)
        let version = NSTextField(labelWithString: "Version \(appVersion)")
        version.font = Typography.footer
        version.textColor = .tertiaryLabelColor

        let footer = NSStackView(views: [updatesButton, version])
        footer.spacing = Spacing.large
        return footer
    }

    private func linkButton(_ title: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        styleLink(button)
        return button
    }

    private func styleLink(_ button: NSButton) {
        button.isBordered = false
        button.font = Typography.footer
        button.contentTintColor = .secondaryLabelColor
        button.lineBreakMode = .byTruncatingTail
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    // MARK: - Rendering

    private func render() {
        guard content != nil else { return }

        statusLabel.stringValue = presentation.statusTitle

        switch presentation.phase {
        case .pendingConsent:
            primaryButton.configure(title: "Start Recording", symbol: "record.circle", prominent: true)
            primaryButton.isEnabled = true
            secondaryButton.configure(title: "Ignore This Call", symbol: "phone.down", prominent: false)
        case .recording, .stopping:
            primaryButton.configure(title: "Stop Recording", symbol: "stop.fill", prominent: true)
            primaryButton.isEnabled = presentation.canStop
            secondaryButton.configure(title: "Discard Recording\u{2026}", symbol: "trash", prominent: false)
        case .idle:
            primaryButton.configure(title: "Import Audio or Video…", symbol: "square.and.arrow.down", prominent: true)
            primaryButton.isEnabled = !isImportingMedia
            secondaryButton.configure(title: "Record Manually", symbol: "record.circle", prominent: false)
        }

        decisionLabel.stringValue = presentation.lastDecisionTitle ?? ""
        decisionLabel.isHidden = presentation.lastDecisionTitle == nil

        renderErrors()
        renderRecent()
        updatesButton.title = updateTitle ?? "Check for Updates\u{2026}"
        updatesButton.contentTintColor = updateTitle == nil ? .secondaryLabelColor : BrandColors.accent
        renderDetail()
    }

    private func renderErrors() {
        errorStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        errorStack.isHidden = errors.isEmpty
        for (index, error) in errors.enumerated() {
            let button = linkButton("\u{26A0} " + AppControlPresentation.errorTitle(error), action: #selector(errorTapped(_:)))
            button.tag = index
            button.contentTintColor = .systemOrange
            errorStack.addArrangedSubview(button)
            if error.kind == .missingPermissions {
                errorStack.addArrangedSubview(linkButton("\u{2192} Open System Settings", action: #selector(privacyTapped)))
            }
        }
    }

    private func renderRecent() {
        guard content != nil else { return }
        recentStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        recentStack.isHidden = recent.isEmpty
        guard !recent.isEmpty else { return }

        let header = NSTextField(labelWithString: "RECENT")
        header.font = Typography.sectionHeader
        header.textColor = .tertiaryLabelColor
        recentStack.addArrangedSubview(header)
        recentStack.setCustomSpacing(Spacing.xsmall, after: header)
        for item in recent {
            let row = HomeRecentRow(title: Self.recentTitle(item), subtitle: Self.recentSubtitle(item))
            let path = item.mergedPath
            row.onClick = { [weak self] in self?.onOpenRecording?(path) }
            recentStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: recentStack.widthAnchor).isActive = true
        }
    }

    static func recentTitle(_ item: RecordingItem) -> String {
        item.title ?? item.importedFilename ?? "Untitled recording"
    }

    static func recentSubtitle(_ item: RecordingItem) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return [formatter.string(from: item.timestamp), item.sourceAppName].compactMap { $0 }.joined(separator: " \u{00B7} ")
    }

    private func renderDetail() {
        guard presentation.showsStop, let startedAt = recordingStartedAt else {
            elapsedTimer?.invalidate()
            elapsedTimer = nil
            detailLabel.font = Typography.control
            detailLabel.textColor = .secondaryLabelColor
            detailLabel.stringValue = presentation.phase == .pendingConsent
                ? "An app is using the microphone."
                : "A call is picked up when an app takes the microphone."
            return
        }
        detailLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        detailLabel.textColor = BrandColors.accent
        detailLabel.stringValue = Self.elapsedText(Date().timeIntervalSince(startedAt))

        if elapsedTimer == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.renderDetail() }
            RunLoop.main.add(timer, forMode: .common)
            elapsedTimer = timer
        }
    }

    static func elapsedText(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval))
        let (hours, minutes, seconds) = (total / 3600, total / 60 % 60, total % 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }

    // MARK: - Actions

    @objc private func primaryTapped() {
        switch presentation.phase {
        case .idle: onImportMedia?()
        case .pendingConsent: actions?.homeStartRecording()
        case .recording, .stopping: actions?.homeStopRecording()
        }
    }

    @objc private func secondaryTapped() {
        switch presentation.phase {
        case .pendingConsent: actions?.homeIgnoreCall()
        case .recording, .stopping: actions?.homeDiscardRecording()
        case .idle: actions?.homeStartRecording()
        }
    }

    @objc private func errorTapped(_ sender: NSButton) {
        guard errors.indices.contains(sender.tag) else { return }
        actions?.homeShowError(errors[sender.tag])
    }

    @objc private func privacyTapped() {
        actions?.homeOpenPrivacySettings()
    }

    @objc private func updatesTapped() {
        actions?.homeCheckForUpdates()
    }
}

// MARK: - Primary button

final class HomePrimaryButton: NSButton {
    private var prominent = true

    init() {
        super.init(frame: .zero)
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 8
        imagePosition = .imageLeading
        imageHugsTitle = true
        heightAnchor.constraint(equalToConstant: 36).isActive = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("HomePrimaryButton is built in code only")
    }

    func configure(title: String, symbol: String, prominent: Bool) {
        self.prominent = prominent
        let color: NSColor = prominent ? .white : .labelColor
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: Typography.controlStrong, .foregroundColor: color
        ])
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        contentTintColor = color
        needsDisplay = true
    }

    override var isEnabled: Bool {
        didSet { needsDisplay = true }
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let fill = prominent ? BrandColors.accent : NSColor.quaternaryLabelColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fill.cgColor
        }
        layer?.opacity = isEnabled ? 1 : 0.5
    }
}

// MARK: - Recent row

final class HomeRecentRow: NSView {
    var onClick: (() -> Void)?
    private var hovered = false

    init(title: String, subtitle: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = Typography.rowPrimary
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let subtitleLabel = NSTextField(labelWithString: subtitle)
        subtitleLabel.font = Typography.rowSecondary
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let text = NSStackView(views: [titleLabel, subtitleLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = Spacing.micro
        text.translatesAutoresizingMaskIntoConstraints = false
        addSubview(text)
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.small),
            text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.small),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 44)
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(title), \(subtitle)")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("HomeRecentRow is built in code only")
    }

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 || event.keyCode == 36 {
            onClick?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hovered = false
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with _: NSEvent) { /* no-op */ }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick?()
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (hovered ? NSColor.quaternaryLabelColor : NSColor.clear).cgColor
        }
    }
}
