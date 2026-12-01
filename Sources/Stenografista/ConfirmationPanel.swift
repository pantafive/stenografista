import AppKit

final class ConfirmationPanel: NSPanel {
    var onKeep: (() -> Void)?
    var onDiscard: (() -> Void)?
    var onBlacklist: ((String, String) -> Void)?

    private let countdownBar = NSView()
    private var countdownConstraint: NSLayoutConstraint?
    private var animator: Timer?
    private var excludeCheckbox: NSButton?
    private var triggeringApp: TriggeringApp?

    init(timeout: TimeInterval, triggeringApp: TriggeringApp? = nil) {
        self.triggeringApp = triggeringApp

        let width: CGFloat = 320
        let height: CGFloat = triggeringApp != nil ? 96 : 72

        let screenFrame = NSScreen.main?.visibleFrame ?? .zero
        let x = screenFrame.maxX - width - 12
        let y = screenFrame.maxY - height - 8

        super.init(
            contentRect: NSRect(x: x, y: y, width: width, height: height),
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

        setupContent(timeout: timeout)
    }

    private func setupContent(timeout: TimeInterval) {
        let container = NSVisualEffectView()
        container.material = .hudWindow
        container.state = .active
        container.wantsLayer = true
        container.layer?.cornerRadius = 12
        container.layer?.masksToBounds = true

        contentView = container

        countdownBar.wantsLayer = true
        countdownBar.layer?.backgroundColor = BrandColors.accent.cgColor
        countdownBar.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(countdownBar)

        let barWidth = countdownBar.widthAnchor.constraint(equalTo: container.widthAnchor)
        countdownConstraint = barWidth

        NSLayoutConstraint.activate([
            countdownBar.topAnchor.constraint(equalTo: container.topAnchor),
            countdownBar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            countdownBar.heightAnchor.constraint(equalToConstant: 3),
            barWidth
        ])

        let titleLabel = NSTextField(labelWithString: "Call Detected")
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(titleLabel)

        let iconView = NSImageView()
        let iconName = "phone.badge.waveform"
        if let img = NSImage(systemSymbolName: iconName, accessibilityDescription: nil) {
            iconView.image = img
            iconView.contentTintColor = BrandColors.accent
        }
        iconView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(iconView)

        let discardButton = NSButton(title: "Ignore", target: self, action: #selector(discardTapped))
        discardButton.bezelStyle = .rounded
        discardButton.controlSize = .large
        discardButton.contentTintColor = NSColor(white: 1.0, alpha: 0.6)
        discardButton.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(discardButton)

        let keepButton = NSButton(title: "Start", target: self, action: #selector(keepTapped))
        keepButton.isBordered = false
        keepButton.keyEquivalent = "\r"
        keepButton.wantsLayer = true
        keepButton.layer?.backgroundColor = BrandColors.accent.cgColor
        keepButton.layer?.cornerRadius = 6
        keepButton.font = .systemFont(ofSize: NSFont.systemFontSize(for: .large), weight: .medium)
        keepButton.contentTintColor = .white
        keepButton.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(keepButton)

        let rowCenterY: CGFloat = triggeringApp != nil ? -4 : 2

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            iconView.centerYAnchor.constraint(equalTo: container.centerYAnchor, constant: rowCenterY),
            iconView.widthAnchor.constraint(equalToConstant: 20),
            iconView.heightAnchor.constraint(equalToConstant: 20),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            titleLabel.centerYAnchor.constraint(equalTo: container.centerYAnchor, constant: rowCenterY),

            discardButton.trailingAnchor.constraint(equalTo: keepButton.leadingAnchor, constant: -8),
            discardButton.centerYAnchor.constraint(equalTo: container.centerYAnchor, constant: rowCenterY),

            keepButton.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            keepButton.centerYAnchor.constraint(equalTo: container.centerYAnchor, constant: rowCenterY),
            keepButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 60),
            keepButton.heightAnchor.constraint(equalToConstant: 28)
        ])

        if let app = triggeringApp {
            let checkbox = NSButton(checkboxWithTitle: "Don't record \(app.name)", target: nil, action: nil)
            checkbox.font = .systemFont(ofSize: 11)
            checkbox.translatesAutoresizingMaskIntoConstraints = false
            checkbox.state = .off
            let checkboxAttr = NSAttributedString(
                string: "Don't record \(app.name)",
                attributes: [
                    .foregroundColor: NSColor.white,
                    .font: NSFont.systemFont(ofSize: 11)
                ]
            )
            checkbox.attributedTitle = checkboxAttr
            container.addSubview(checkbox)
            self.excludeCheckbox = checkbox

            NSLayoutConstraint.activate([
                checkbox.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
                checkbox.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8)
            ])
        }

        startCountdown(timeout: timeout)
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
