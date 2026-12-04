import AppKit

final class ConfirmationPanel: NSPanel {
    struct Content {
        var symbol: String
        var title: String
        var detail: String
        var cancelTitle: String
        var confirmTitle: String

        static func consent(appName: String) -> Self {
            Self(symbol: "dot.radiowaves.left.and.right", title: "Record this call?",
                 detail: "\(appName) is using the microphone.", cancelTitle: "Ignore", confirmTitle: "Record")
        }

        static let discard = Self(
            symbol: "trash", title: "Discard this recording?",
            detail: "The audio recorded so far is deleted and cannot be recovered.",
            cancelTitle: "Keep Recording", confirmTitle: "Discard"
        )
    }

    var onKeep: (() -> Void)?
    var onDiscard: (() -> Void)?
    var onBlacklist: ((String, String) -> Void)?

    private let countdownBar = NSView()
    private var countdownConstraint: NSLayoutConstraint?
    private var animator: Timer?
    private var excludeCheckbox: NSButton?
    private var triggeringApp: TriggeringApp?

    init(timeout: TimeInterval?, triggeringApp: TriggeringApp? = nil, content: Content? = nil) {
        self.triggeringApp = triggeringApp
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 120),
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        title = ""
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        isMovableByWindowBackground = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(button)?.isHidden = true
        }

        setupContent(content ?? .consent(appName: triggeringApp?.name ?? "An app"), timeout: timeout)
        guard let contentView else { return }
        contentView.layoutSubtreeIfNeeded()
        let size = NSSize(width: Self.width, height: contentView.fittingSize.height)
        let screenFrame = NSScreen.main?.visibleFrame ?? .zero
        setFrame(NSRect(x: screenFrame.maxX - size.width - 12, y: screenFrame.maxY - size.height - 8,
                        width: size.width, height: size.height), display: false)
    }

    private static let width: CGFloat = 356

    private func setupContent(_ content: Content, timeout: TimeInterval?) {
        let container = NSVisualEffectView()
        container.material = .popover
        container.state = .active
        container.wantsLayer = true
        container.layer?.cornerRadius = 16
        container.layer?.masksToBounds = true
        contentView = container

        countdownBar.wantsLayer = true
        countdownBar.layer?.backgroundColor = BrandColors.accent.cgColor
        countdownBar.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(countdownBar)
        let barWidth = countdownBar.widthAnchor.constraint(equalTo: container.widthAnchor)
        countdownConstraint = barWidth

        let tile = NSView()
        tile.wantsLayer = true
        tile.layer?.cornerRadius = 8
        tile.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: content.symbol, accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 15, weight: .semibold)
        icon.contentTintColor = BrandColors.accent
        icon.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(icon)

        let titleLabel = NSTextField(labelWithString: content.title)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        let detailLabel = NSTextField(wrappingLabelWithString: content.detail)
        detailLabel.font = .systemFont(ofSize: 12)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.preferredMaxLayoutWidth = Self.width - 76
        let text = NSStackView(views: [titleLabel, detailLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1

        let ignore = NSButton(title: content.cancelTitle, target: self, action: #selector(discardTapped))
        ignore.controlSize = .large
        SettingsViewController.styleSecondary(ignore)
        let record = NSButton(title: content.confirmTitle, target: self, action: #selector(keepTapped))
        record.controlSize = .large
        record.bezelStyle = .push
        record.keyEquivalent = "\r"
        record.bezelColor = BrandColors.accent
        if #available(macOS 26.0, *) { record.bezelStyle = .glass }
        let buttons = NSStackView(views: [ignore, record])
        buttons.distribution = .fillEqually
        buttons.spacing = 8

        var views: [NSView] = [tile, text, buttons]
        if let app = triggeringApp {
            let checkbox = NSButton(checkboxWithTitle: "Don\u{2019}t record \(app.name)", target: nil, action: nil)
            checkbox.font = .systemFont(ofSize: 11)
            checkbox.state = .off
            excludeCheckbox = checkbox
            views.append(checkbox)
        }
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
        }
        let bottomView = excludeCheckbox ?? buttons
        NSLayoutConstraint.activate([
            countdownBar.topAnchor.constraint(equalTo: container.topAnchor),
            countdownBar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            countdownBar.heightAnchor.constraint(equalToConstant: 3),
            barWidth,
            container.widthAnchor.constraint(equalToConstant: Self.width),
            tile.topAnchor.constraint(equalTo: container.topAnchor, constant: 16),
            tile.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            tile.widthAnchor.constraint(equalToConstant: 36),
            tile.heightAnchor.constraint(equalToConstant: 36),
            icon.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
            text.leadingAnchor.constraint(equalTo: tile.trailingAnchor, constant: 12),
            text.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -14),
            text.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
            buttons.topAnchor.constraint(equalTo: tile.bottomAnchor, constant: 12),
            buttons.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            buttons.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            bottomView.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -14)
        ])
        if let checkbox = excludeCheckbox {
            NSLayoutConstraint.activate([
                checkbox.topAnchor.constraint(equalTo: buttons.bottomAnchor, constant: 10),
                checkbox.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14)
            ])
        }

        if let timeout {
            startCountdown(timeout: timeout)
        } else {
            countdownBar.isHidden = true
        }
    }

    private func startCountdown(timeout: TimeInterval) {
        let start = CACurrentMediaTime()
        let interval = 1.0 / 30.0
        animator = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let elapsed = CACurrentMediaTime() - start
            let fraction = max(0, 1.0 - elapsed / timeout)
            self.countdownConstraint?.isActive = false
            guard let contentView = self.contentView else { return }
            self.countdownConstraint = self.countdownBar.widthAnchor.constraint(
                equalTo: contentView.widthAnchor, multiplier: fraction
            )
            self.countdownConstraint?.isActive = true
            self.contentView?.layoutSubtreeIfNeeded()
            if fraction <= 0 {
                timer.invalidate()
            }
        }
    }

    @objc private func keepTapped() {
        onKeep?()
        dismiss()
    }

    @objc private func discardTapped() {
        if let app = triggeringApp, excludeCheckbox?.state == .on {
            onBlacklist?(app.bundleID, app.name)
        } else {
            onDiscard?()
        }
        dismiss()
    }

    func dismiss() {
        animator?.invalidate()
        animator = nil
        orderOut(nil)
    }

    deinit {
        animator?.invalidate()
    }
}
