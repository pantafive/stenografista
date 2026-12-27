import AppKit

final class RecordingCellView: NSTableCellView {
    enum PipelineState: Equatable {
        case recording
        case merging
        case queuedTranscription
        case transcribing
        case queuedSummary
        case summarizing
        case waitingForMemory
        case done
        case cancelled
        case failed
        case noSpeech
        case none

        var isActive: Bool { self == .merging || self == .transcribing || self == .summarizing }
    }

    private let titleLabel = NSTextField(labelWithString: "")
    private let lockIcon = NSImageView.lockIcon()
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let progress = ThinProgressView()
    private var state: PipelineState = .none

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("RecordingCellView is built in code only")
    }

    private func setupViews() {
        titleLabel.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.lineBreakMode = .byTruncatingTail
        textField = titleLabel

        let titleRow = NSStackView(views: [titleLabel, lockIcon])
        titleRow.spacing = 4
        let stack = NSStackView(views: [titleRow, subtitleLabel, statusLabel, progress])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.setCustomSpacing(6, after: statusLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleRow.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            subtitleLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            statusLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            progress.widthAnchor.constraint(equalTo: stack.widthAnchor),
            progress.heightAnchor.constraint(equalToConstant: 3)
        ])
    }

    func configure(with item: RecordingItem, state: PipelineState) {
        self.state = state
        titleLabel.stringValue = Self.title(for: item)
        lockIcon.isHidden = !item.isLocked
        subtitleLabel.stringValue = Self.subtitle(for: item)
        let status = Self.statusText(for: state)
        statusLabel.stringValue = status ?? ""
        statusLabel.isHidden = status == nil
        statusLabel.textColor = state == .failed ? .controlAccentColor : .secondaryLabelColor
        progress.isHidden = !state.isActive
        progress.isAnimating = state.isActive
        toolTip = (state == .failed || state == .noSpeech ? item.processingReason : nil)
            ?? (state == .failed && !item.hasTranscript ? nil : Self.tooltip(for: state))
        let spoken = [titleLabel.stringValue, item.isLocked ? "Locked" : nil, subtitleLabel.stringValue, status]
        setAccessibilityLabel(spoken.compactMap { $0 }.joined(separator: ", "))
    }

    func configureImporting(_ name: String) {
        state = .transcribing
        titleLabel.stringValue = name
        lockIcon.isHidden = true
        subtitleLabel.stringValue = "Importing\u{2026}"
        statusLabel.isHidden = true
        progress.isHidden = false
        progress.fraction = nil
        progress.isAnimating = true
        toolTip = nil
        setAccessibilityLabel("\(name), importing")
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            let emphasized = backgroundStyle == .emphasized
            subtitleLabel.textColor = emphasized ? .alternateSelectedControlTextColor : .secondaryLabelColor
            lockIcon.contentTintColor = emphasized ? .alternateSelectedControlTextColor : Palette.accent
            statusLabel.textColor = emphasized ? .alternateSelectedControlTextColor
                : state == .failed ? .controlAccentColor : .secondaryLabelColor
        }
    }

    static func height(for state: PipelineState) -> CGFloat {
        if state.isActive { return 76 }
        return statusText(for: state) == nil ? 50 : 67
    }

    static func title(for item: RecordingItem) -> String {
        item.name ?? "Untitled Recording"
    }

    static func subtitle(for item: RecordingItem) -> String {
        var parts: [String] = []
        if item.isImported, let name = item.importedFilename, item.title != nil, item.title != name {
            parts.append(name)
        } else {
            parts.append(item.timeString)
            if !item.isImported, let app = item.sourceAppName { parts.append(app) }
        }
        if let duration = item.duration { parts.append(minutesText(duration)) }
        return parts.joined(separator: "  \u{00B7}  ")
    }

    static func minutesText(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        guard minutes >= 60 else { return "\(minutes) min" }
        let rest = minutes % 60
        return rest == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(rest) min"
    }

    static func statusText(for state: PipelineState) -> String? {
        switch state {
        case .recording: return "Recording\u{2026}"
        case .merging: return "Merging audio\u{2026}"
        case .queuedTranscription: return "Waiting to transcribe"
        case .transcribing: return "Transcribing\u{2026}"
        case .queuedSummary: return "Waiting to summarize"
        case .summarizing: return "Summarizing\u{2026}"
        case .waitingForMemory: return "Waiting for memory"
        case .cancelled: return "Skipped"
        case .failed: return "Failed"
        case .noSpeech: return "No speech"
        case .done, .none: return nil
        }
    }

    static func tooltip(for state: PipelineState) -> String? {
        switch state {
        case .recording, .merging: return nil
        case .queuedTranscription: return "Queued for transcription"
        case .transcribing: return "Transcribing\u{2026}"
        case .queuedSummary: return "Queued for summary"
        case .summarizing: return "Summarizing\u{2026}"
        case .waitingForMemory: return "Waiting for memory \u{2014} resumes automatically"
        case .done: return nil
        case .cancelled: return "Skipped \u{2014} won\u{2019}t be processed automatically"
        case .failed: return "Summarization failed repeatedly \u{2014} Summarize Again to retry, or pick a smaller model"
        case .noSpeech: return "No speech detected \u{2014} nothing to summarize"
        case .none: return nil
        }
    }
}

final class ListRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { true }
        set { _ = newValue }
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        isSelected ? .emphasized : .normal
    }

    override var isGroupRowStyle: Bool {
        get { false }
        set { _ = newValue }
    }

    override func drawSelection(in _: NSRect) {
        Palette.accent.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: Spacing.small, dy: 0), xRadius: 10, yRadius: 10).fill()
    }
}

final class ThinProgressView: NSView {
    private let bar = CALayer()

    var isAnimating = false {
        didSet {
            guard isAnimating != oldValue else { return }
            needsLayout = true
        }
    }

    var fraction: Double? {
        didSet {
            guard fraction != oldValue else { return }
            needsLayout = true
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 1.5
        layer?.masksToBounds = true
        bar.cornerRadius = 1.5
        layer?.addSublayer(bar)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("ThinProgressView is built in code only")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Palette.fill2.cgColor
            bar.backgroundColor = NSColor.controlAccentColor.cgColor
        }
    }

    override func layout() {
        super.layout()
        let width = bounds.width * min(1, max(0, fraction ?? 0.42))
        CATransaction.begin()
        CATransaction.setDisableActions(fraction == nil)
        bar.frame = CGRect(x: 0, y: 0, width: width, height: bounds.height)
        CATransaction.commit()
        bar.removeAnimation(forKey: "slide")
        guard isAnimating, fraction == nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let slide = CABasicAnimation(keyPath: "position.x")
        slide.fromValue = -width / 2
        slide.toValue = bounds.width + width / 2
        slide.duration = 1.4
        slide.repeatCount = .infinity
        bar.add(slide, forKey: "slide")
    }
}
