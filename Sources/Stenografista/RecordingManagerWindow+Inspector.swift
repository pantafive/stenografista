import AppKit

extension RecordingManagerWindow {
    // MARK: - Inspector

    func buildInspectorPanel() -> NSView {
        let container = SurfaceView()
        container.wantsLayer = true
        container.translatesAutoresizingMaskIntoConstraints = false
        let tabs = NSSegmentedControl(labels: ["Speakers", "Info"], trackingMode: .selectOne,
                                      target: self, action: #selector(inspectorTabChanged(_:)))
        tabs.selectedSegment = 0
        tabs.setAccessibilityLabel("Inspector")
        tabs.translatesAutoresizingMaskIntoConstraints = false
        inspectorTabs = tabs
        container.addSubview(tabs)
        NSLayoutConstraint.activate([
            tabs.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor, constant: 8),
            tabs.centerXAnchor.constraint(equalTo: container.centerXAnchor)
        ])
        let speakers = buildSpeakerSidebar()
        let info = buildInfoPane()
        info.isHidden = true
        infoPaneView = info
        for pane in [speakers, info] {
            container.addSubview(pane)
            NSLayoutConstraint.activate([
                pane.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 8),
                pane.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                pane.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                pane.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
        }
        return container
    }

    @objc func inspectorTabChanged(_ sender: NSSegmentedControl) {
        selectInspectorPane(sender.selectedSegment)
    }

    func selectInspectorPane(_ index: Int) {
        inspectorTabs?.selectedSegment = index
        speakerSidebarView?.isHidden = index != 0
        infoPaneView?.isHidden = index != 1
        if index == 1 { updateInfoPane() }
    }

    // MARK: - Info

    private func buildInfoPane() -> NSView {
        let stack = SpeakerInfoStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 14, bottom: 14, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = stack
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        ])
        infoStack = stack
        return scroll
    }

    func updateInfoPane() {
        guard let stack = infoStack else { return }
        guard let item = selectedItem else {
            stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
            return
        }
        let mergedPath = item.mergedPath
        let retentionDays = cachedConfig.autoCleanAudioDays
        let speakerCount = speakerSidebarPath == mergedPath ? speakerSidebarModel.map(Self.speakerCount) : nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let metadata = RecordingMetadataStore.load(from: PathUtils.metaPath(for: mergedPath))
            let rows = Self.infoRows(item: item, metadata: metadata, speakers: speakerCount, retentionDays: retentionDays)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.selectedItem?.mergedPath == mergedPath else { return }
                self.fillInfoPane(rows: rows, item: item)
            }
        }
    }

    private static func speakerCount(_ model: SpeakerSidebar) -> Int {
        model.groups.filter { $0.isHost || $0.personID != nil }.count + model.unnamedCount
    }

    struct InfoRow {
        let label: String
        let value: String
        var tooltip: String?
    }

    static func infoRows(item: RecordingItem, metadata: RecordingMetadata?, speakers: Int?, retentionDays: Int) -> [InfoRow] {
        var rows: [InfoRow] = []
        if item.isImported {
            rows.append(InfoRow(label: "File", value: item.importedFilename ?? "\u{2014}", tooltip: item.importedPath))
        } else if let source = metadata?.sourceApp, let name = source.displayName {
            rows.append(InfoRow(label: "App", value: name, tooltip: source.bundleID))
        }
        let date = DateFormatter()
        date.setLocalizedDateFormatFromTemplate("dMMMyyyyjjmm")
        rows.append(InfoRow(label: "Recorded", value: date.string(from: item.timestamp)))
        if let duration = item.duration {
            rows.append(InfoRow(label: "Length", value: DetailText.timeText(duration)))
        }
        if let stt = metadata?.stt {
            rows.append(InfoRow(label: "Speech model", value: shortName(STTModel.displayName(stored: stt.model))))
            rows.append(InfoRow(label: "Language", value: languageName(stt.language)))
        }
        if let speakers, speakers > 0 {
            rows.append(InfoRow(label: "Speakers", value: "\(speakers)"))
        }
        if let summary = metadata?.summary {
            let name = Config.summaryModelChoices.first { $0.id == summary.model }?.name ?? modelName(summary.model)
            rows.append(InfoRow(label: "Summary model", value: shortName(name), tooltip: summary.model))
            if summary.language != nil {
                rows.append(InfoRow(label: "Summary language", value: languageName(summary.language)))
            }
            if let prompt = summary.customPrompt, !prompt.isEmpty {
                rows.append(InfoRow(label: "Custom prompt", value: prompt, tooltip: prompt))
            }
        }
        rows.append(InfoRow(label: "Audio", value: audioState(item: item, retentionDays: retentionDays)))
        if let build = metadata?.appBuild {
            rows.append(InfoRow(label: "App build", value: build))
        }
        return rows
    }

    private static func modelName(_ id: String) -> String {
        let last = id.split(separator: "/").last.map(String.init) ?? id
        let trimmed = last.replacingOccurrences(of: "-(MLX|AWQ|\\d+bit)", with: "", options: [.regularExpression, .caseInsensitive])
        return trimmed.replacingOccurrences(of: "-", with: " ")
    }

    private static func shortName(_ name: String) -> String {
        guard let paren = name.firstIndex(of: "(") else { return name }
        return name[..<paren].trimmingCharacters(in: .whitespaces)
    }

    private static func languageName(_ code: String?) -> String {
        guard let code else { return "Auto-detect" }
        return SupportedLanguages.all.first { $0.code == code }?.name ?? code
    }

    private static func audioState(item: RecordingItem, retentionDays: Int) -> String {
        guard item.hasAudio || item.hasMic || item.hasSystem || item.captureStage != nil else { return "Deleted" }
        guard retentionDays > 0, !item.isLocked else { return "Kept" }
        let age = Int(Date().timeIntervalSince(item.timestamp) / 86400)
        let left = max(1, retentionDays - age)
        return left == 1 ? "Deleted in 1 day" : "Deleted in \(left) days"
    }

    private func fillInfoPane(rows: [InfoRow], item: RecordingItem) {
        guard let stack = infoStack else { return }
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for row in rows {
            let view = InfoRowView(row: row)
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true
        }
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.heightAnchor.constraint(equalToConstant: 12).isActive = true
        stack.addArrangedSubview(spacer)
        var actions: [(String, Selector, Bool)] = [
            ("Transcribe Again\u{2026}", #selector(retranscribe), item.hasAudio),
            ("Summarize Again\u{2026}", #selector(resummarize), item.hasTranscript && app?.config.summaryEnabled != false),
            ("Show in Finder", #selector(showSelectedInFinder), true)
        ]
        if !item.hasAudio { actions.removeFirst() }
        for (title, action, enabled) in actions {
            let button = NSButton(title: title, target: self, action: action)
            button.bezelStyle = .push
            if #available(macOS 26.0, *) { button.bezelStyle = .glass }
            button.controlSize = .regular
            button.isEnabled = enabled
            button.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(button)
            stack.setCustomSpacing(4, after: button)
            button.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -26).isActive = true
        }
    }

    @objc func showSelectedInFinder() {
        guard let item = selectedItem else { return }
        let fm = FileManager.default
        let path = [item.mergedPath, item.summaryPath, item.transcriptPath, PathUtils.metaPath(for: item.mergedPath)]
            .first { fm.fileExists(atPath: $0) } ?? item.mergedPath
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    // MARK: - Import dock

    func buildImportDock() -> NSView {
        let dock = ImportDockView()
        dock.onDrop = { [weak self] urls in self?.importMedia(urls) }
        dock.canAccept = { [weak self] in self?.isImportingMedia == false }
        let icon = NSImageView(image: NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 20, weight: .regular)
        icon.contentTintColor = .tertiaryLabelColor
        let label = NSTextField(labelWithString: "Drop audio or video here")
        label.font = .systemFont(ofSize: 13)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        dock.label = label
        let choose = NSButton(title: "Choose Files\u{2026}", target: self, action: #selector(chooseFilesToImport))
        choose.bezelStyle = .push
        if #available(macOS 26.0, *) { choose.bezelStyle = .glass }
        let stack = NSStackView(views: [icon, label, choose])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.setCustomSpacing(10, after: label)
        stack.translatesAutoresizingMaskIntoConstraints = false
        dock.addSubview(stack)
        NSLayoutConstraint.activate([
            dock.heightAnchor.constraint(equalToConstant: 150),
            stack.centerXAnchor.constraint(equalTo: dock.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: dock.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: dock.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: dock.trailingAnchor, constant: -12)
        ])
        dock.setAccessibilityElement(true)
        dock.setAccessibilityRole(.group)
        dock.setAccessibilityLabel("Import audio or video")
        return dock
    }
}

// MARK: - Again sheets

extension RecordingManagerWindow {
    static let summaryLanguages: [(name: String, code: String?)] = [
        ("Auto-detect", nil), ("English", "en"), ("Russian", "ru"),
        ("German", "de"), ("Spanish", "es"), ("French", "fr"), ("Chinese", "zh")
    ]

    @objc func resummarize() {
        guard let item = selectedItem, item.hasTranscript, let window, window.attachedSheet == nil else { return }
        let meta = RecordingMetadataStore.load(from: PathUtils.metaPath(for: item.mergedPath))
        let model = meta?.summary?.model ?? cachedConfig.summaryModel
        let language = meta?.summary?.language ?? cachedConfig.summaryLanguage
        let models = Config.summaryModelChoices.map { ($0.name, Optional($0.id)) }
        presentAgainSheet(
            title: "Summarize Again",
            message: "The summary and title are written again from the transcript.",
            models: (models, model), languages: (Self.summaryLanguages, language),
            action: "Summarize"
        ) { [weak self] modelID, language in
            self?.runResummarize(item: item, modelID: modelID, language: language)
        }
    }

    @objc func retranscribe() {
        guard let item = selectedItem, item.hasAudio, let window, window.attachedSheet == nil else { return }
        let meta = RecordingMetadataStore.load(from: PathUtils.metaPath(for: item.mergedPath))
        let stored = meta?.stt.flatMap { STTModel(storedValue: $0.model) } ?? cachedConfig.sttModel
        let model = (stored.runs() ? stored : .parakeet).rawValue
        let language = meta?.stt?.language ?? cachedConfig.sttLanguage
        let models = STTModel.allCases.map { ($0.displayName, Optional($0.rawValue)) }
        let message = if app?.config.summaryEnabled != false, item.autoSummary {
            "The transcript is replaced. The summary and title are written again."
        } else if isTitleModelAvailable() {
            "The transcript is replaced and the title is written again. The summary stays as it is."
        } else {
            "The transcript is replaced. The summary and title stay as they are."
        }
        presentAgainSheet(
            title: "Transcribe Again",
            message: message,
            models: (models, model), languages: (SupportedLanguages.all, language),
            action: "Transcribe"
        ) { [weak self] modelID, language in
            self?.runRetranscribe(item: item, modelID: modelID, language: language)
        }
    }

    private func presentAgainSheet(
        title: String, message: String,
        models: (choices: [(name: String, code: String?)], current: String?),
        languages: (choices: [(name: String, code: String?)], current: String?),
        action: String, onConfirm: @escaping (String?, String?) -> Void
    ) {
        guard let window else { return }
        let modelPopup = Self.popup(models.choices, selected: models.current)
        STTModelPopup.disableUnsupported(in: modelPopup)
        let languagePopup = Self.popup(languages.choices, selected: languages.current)
        let sheet = AgainSheet(title: title, message: message, rows: [("Model", modelPopup), ("Language", languagePopup)],
                               action: action)
        if capturesSheets {
            capturedSheet = sheet
            return
        }
        window.beginSheet(sheet) { response in
            guard response == .OK else { return }
            onConfirm(modelPopup.selectedItem?.representedObject as? String,
                      languagePopup.selectedItem?.representedObject as? String)
        }
    }

    private static func popup(_ choices: [(name: String, code: String?)], selected: String?) -> NSPopUpButton {
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        for (index, choice) in choices.enumerated() {
            popup.addItem(withTitle: choice.name)
            popup.lastItem?.representedObject = choice.code
            if choice.code == selected { popup.selectItem(at: index) }
        }
        return popup
    }

    private func runResummarize(item: RecordingItem, modelID: String?, language: String?) {
        guard let app else { return }
        let prompt = app.config.summaryPrompt
        let mergedPath = item.mergedPath
        let srtPath = item.transcriptPath
        let summaryPath = item.summaryPath
        let debugPath = PathUtils.summaryDebugPath(for: mergedPath)
        let settings = RecordingMetadata.SummarySettings(
            model: modelID ?? Config.defaultSummaryModel,
            language: language,
            customPrompt: prompt == .custom ? app.config.summaryCustomPrompt : nil
        )
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let fm = FileManager.default
            try? fm.removeItem(atPath: summaryPath)
            try? fm.removeItem(atPath: debugPath)
            RecordingMetadataStore.clearPipelineTitleIfNotUserEdited(at: PathUtils.metaPath(for: mergedPath))
            DispatchQueue.main.async { [weak self] in
                RecordingContentCache.invalidate(for: mergedPath)
                self?.refreshList()
                self?.loadContentForSelectedTab()
            }
            app.resummarizeRecording(mergedPath: mergedPath, srtPath: srtPath, settings: settings)
        }
    }

    private func runRetranscribe(item: RecordingItem, modelID: String?, language: String?) {
        guard let app else { return }
        let mergedPath = item.mergedPath
        audioPlayerView.stop()
        app.retranscribeRecording(
            mergedPath: mergedPath,
            settings: RecordingMetadata.STTSettings(model: modelID ?? app.config.sttModel.rawValue, language: language)
        )
        RecordingContentCache.invalidate(for: mergedPath)
        if selectedItem?.mergedPath == mergedPath {
            selectedItem?.hasTranscript = false
            selectedItem?.hasSummary = false
        }
        lastPipelineProcessingThis = true
        refreshList()
        loadContentForSelectedTab()
    }
}

// MARK: - Views

private final class SpeakerInfoStackView: NSStackView {
    override var isFlipped: Bool { true }
}

private final class InfoRowView: NSView {
    init(row: RecordingManagerWindow.InfoRow) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(labelWithString: row.label)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        let value = NSTextField(labelWithString: row.value)
        value.font = .systemFont(ofSize: 12)
        value.alignment = .right
        value.lineBreakMode = .byTruncatingTail
        value.isSelectable = true
        value.toolTip = row.tooltip
        value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let line = NSBox()
        line.boxType = .custom
        line.borderWidth = 0
        line.fillColor = Palette.separator
        for view in [label, value, line] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            value.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 12),
            value.trailingAnchor.constraint(equalTo: trailingAnchor),
            value.centerYAnchor.constraint(equalTo: centerYAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
            line.heightAnchor.constraint(equalToConstant: 1)
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("InfoRowView is built in code only")
    }
}

private final class AgainSheet: NSWindow {
    init(title: String, message: String, rows: [(String, NSView)], action: String) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 420, height: 200), styleMask: [.titled],
                   backing: .buffered, defer: true)
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 15, weight: .bold)
        let detail = NSTextField(wrappingLabelWithString: message)
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        let grid = NSGridView(views: rows.map { label, control in
            let text = NSTextField(labelWithString: label)
            text.font = .systemFont(ofSize: 13)
            return [text, control]
        })
        grid.rowSpacing = 10
        grid.columnSpacing = 12
        grid.column(at: 0).width = 76
        grid.rowAlignment = .firstBaseline
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelSheet))
        cancel.keyEquivalent = "\u{1b}"
        let confirm = NSButton(title: action, target: self, action: #selector(confirmSheet))
        confirm.keyEquivalent = "\r"
        let buttons = NSStackView(views: [NSView(), cancel, confirm])
        buttons.spacing = 8
        let stack = NSStackView(views: [heading, detail, grid, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(16, after: detail)
        stack.setCustomSpacing(18, after: grid)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 420),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            detail.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40)
        ])
        contentView = content
    }

    @objc private func cancelSheet() {
        sheetParent?.endSheet(self, returnCode: .cancel)
    }

    @objc private func confirmSheet() {
        sheetParent?.endSheet(self, returnCode: .OK)
    }
}

private final class ImportDockView: NSView {
    var onDrop: (([URL]) -> Void)?
    var canAccept: (() -> Bool)?
    weak var label: NSTextField?
    private var isTargeted = false {
        didSet {
            needsDisplay = true
            label?.textColor = isTargeted ? .labelColor : .secondaryLabelColor
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("ImportDockView is built in code only")
    }

    override func draw(_: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: 10, yRadius: 10)
        shape.lineWidth = 1.5
        if isTargeted {
            Palette.accent.withAlphaComponent(0.08).setFill()
            shape.fill()
            Palette.accent.setStroke()
        } else {
            shape.setLineDash([5, 4], count: 2, phase: 0)
            Palette.borderStrong.setStroke()
        }
        shape.stroke()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard canAccept?() != false,
              !MediaImportPanel.importableURLs(MediaImportPanel.fileURLs(from: sender.draggingPasteboard)).isEmpty else { return [] }
        isTargeted = true
        return .copy
    }

    override func draggingExited(_: NSDraggingInfo?) {
        isTargeted = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isTargeted = false
        let urls = MediaImportPanel.importableURLs(MediaImportPanel.fileURLs(from: sender.draggingPasteboard))
        guard !urls.isEmpty else { return false }
        onDrop?(urls)
        return true
    }
}

final class SurfaceView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Palette.window.cgColor
        }
    }
}
