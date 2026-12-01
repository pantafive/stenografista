import AppKit

// MARK: - RecordingCellView

final class RecordingCellView: NSView {
    enum PipelineState: Equatable {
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
    }

    private let primaryLabel = NSTextField(labelWithString: "")
    private let secondaryLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")

    private var state: PipelineState = .none
    private var isHovered = false
    private var hoverTracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupViews()
    }

    private func setupViews() {
        primaryLabel.font = Typography.rowPrimary
        primaryLabel.textColor = .labelColor
        primaryLabel.lineBreakMode = .byTruncatingTail
        primaryLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(primaryLabel)

        secondaryLabel.font = Typography.rowSecondary
        secondaryLabel.textColor = .secondaryLabelColor
        secondaryLabel.lineBreakMode = .byTruncatingTail
        secondaryLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(secondaryLabel)

        statusLabel.font = Typography.footer
        statusLabel.textColor = .tertiaryLabelColor
        statusLabel.alignment = .right
        statusLabel.lineBreakMode = .byClipping
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.setContentHuggingPriority(.required, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(statusLabel)

        NSLayoutConstraint.activate([
            primaryLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.large),
            primaryLabel.trailingAnchor.constraint(lessThanOrEqualTo: statusLabel.leadingAnchor, constant: -Spacing.small),
            primaryLabel.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.medium),

            secondaryLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.large),
            secondaryLabel.trailingAnchor.constraint(lessThanOrEqualTo: statusLabel.leadingAnchor, constant: -Spacing.small),
            secondaryLabel.topAnchor.constraint(equalTo: primaryLabel.bottomAnchor, constant: Spacing.xsmall),

            statusLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.large),
            statusLabel.firstBaselineAnchor.constraint(equalTo: secondaryLabel.firstBaselineAnchor)
        ])
    }

    func configure(with item: RecordingItem, state: PipelineState) {
        self.state = state
        let heading = item.title ?? item.importedFilename
        primaryLabel.stringValue = heading ?? item.timeString

        var secondaryParts: [String] = []
        if heading != nil { secondaryParts.append(item.timeString) }
        secondaryParts.append(item.durationString ?? "—")
        if item.importedFilename != nil {
            secondaryParts.append("Imported")
        } else if let appName = item.sourceAppName {
            secondaryParts.append(appName)
        }
        secondaryLabel.stringValue = secondaryParts.joined(separator: " · ")

        statusLabel.stringValue = Self.statusText(for: state)
        if state == .failed || state == .noSpeech, let reason = item.processingReason {
            toolTip = reason
        } else {
            toolTip = Self.tooltip(for: state)
        }
        refreshStatusColor()
        updateTrackingAreas()
    }

    static func statusText(for state: PipelineState) -> String {
        switch state {
        case .queuedTranscription, .queuedSummary: return "queued"
        case .transcribing: return "transcribing…"
        case .summarizing: return "summarizing…"
        case .waitingForMemory: return "low memory"
        case .done: return "ready"
        case .cancelled: return "skipped"
        case .failed: return "failed"
        case .noSpeech: return "no speech"
        case .none: return ""
        }
    }

    static func tooltip(for state: PipelineState) -> String? {
        switch state {
        case .queuedTranscription: return "Queued for transcription"
        case .transcribing: return "Transcribing…"
        case .queuedSummary: return "Queued for summary"
        case .summarizing: return "Summarizing…"
        case .waitingForMemory: return "Waiting for memory — resumes automatically"
        case .done: return "Transcript & summary ready"
        case .cancelled: return "Skipped — won't be processed automatically"
        case .failed: return "Summarization failed repeatedly — Re-summarize to retry, or pick a smaller model"
        case .noSpeech: return "No speech detected — nothing to summarize"
        case .none: return nil
        }
    }

    private var isActive: Bool { state == .transcribing || state == .summarizing }

    private func refreshStatusColor() {
        statusLabel.textColor = (isActive || isHovered) ? .labelColor : .tertiaryLabelColor
    }

    // MARK: - Hover

    private func pointerIsInside() -> Bool {
        guard let window, !isHiddenOrHasHiddenAncestor else { return false }
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return bounds.contains(p)
    }

    override func layout() {
        super.layout()
        let inside = pointerIsInside()
        if inside != isHovered {
            isHovered = inside
            refreshStatusColor()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTracking = area
    }

    override func mouseEntered(with _: NSEvent) {
        isHovered = true
        refreshStatusColor()
    }

    override func mouseExited(with _: NSEvent) {
        isHovered = false
        refreshStatusColor()
    }
}
