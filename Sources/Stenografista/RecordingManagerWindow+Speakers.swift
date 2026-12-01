import AppKit
import FluidAudio

// MARK: - Speaker Bar

extension RecordingManagerWindow {
    // MARK: - Build

    func buildSpeakerBar() -> NSView {
        let bar = NSView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        let summary = NSTextField(labelWithString: "Speakers")
        summary.font = .systemFont(ofSize: 11)
        summary.textColor = .secondaryLabelColor
        summary.lineBreakMode = .byTruncatingTail
        summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        summary.translatesAutoresizingMaskIntoConstraints = false
        let manage = NSButton(title: "Speakers", target: self, action: #selector(toggleSpeakerSidebar))
        manage.bezelStyle = .texturedRounded
        manage.setButtonType(.pushOnPushOff)
        manage.controlSize = .small
        manage.font = .systemFont(ofSize: 11, weight: .medium)
        manage.image = NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: nil)
        manage.imagePosition = .imageLeading
        manage.setAccessibilityLabel("Speakers panel")
        speakerSidebarToggle = manage
        manage.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(summary)
        bar.addSubview(manage)
        NSLayoutConstraint.activate([
            summary.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 12),
            summary.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            summary.trailingAnchor.constraint(lessThanOrEqualTo: manage.leadingAnchor, constant: -8),
            manage.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -12),
            manage.centerYAnchor.constraint(equalTo: bar.centerYAnchor)
        ])
        speakerSummaryLabel = summary
        speakerBarScrollView = bar
        bar.isHidden = true
        return bar
    }

    func buildSpeakerSidebar() -> NSView {
        let panel = NSView()
        panel.translatesAutoresizingMaskIntoConstraints = false
        let heading = NSTextField(labelWithString: "Speakers")
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.translatesAutoresizingMaskIntoConstraints = false
        let close = NSButton(title: "✕", target: self, action: #selector(toggleSpeakerSidebar))
        close.bezelStyle = .inline
        close.toolTip = "Close speakers"
        close.setAccessibilityLabel("Close speakers")
        close.translatesAutoresizingMaskIntoConstraints = false
        let stack = SpeakerSidebarStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 12, right: 12)
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = stack
        panel.addSubview(heading)
        panel.addSubview(close)
        panel.addSubview(scroll)
        NSLayoutConstraint.activate([
            heading.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 12),
            heading.topAnchor.constraint(equalTo: panel.topAnchor, constant: 8),
            close.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -8),
            close.centerYAnchor.constraint(equalTo: heading.centerYAnchor),
            scroll.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: panel.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        ])
        speakerSidebarView = panel
        speakerSidebarScrollView = scroll
        speakerSidebarStack = stack
        panel.isHidden = true
        return panel
    }

    func clearSpeakerSidebar() {
        speakerLoadGeneration = UUID()
        speakerSidebarModel = nil
        speakerSidebarPath = nil
        expandedSpeakerIDs.removeAll()
        hostSpeakerExpanded = false
        unrecognizedSpeakersExpanded = false
        speakerRowViews.removeAll()
        speakerSidebarStack?.arrangedSubviews.forEach { $0.removeFromSuperview() }
        updateSpeakerBarConstraints(visible: false)
    }

    func refreshSpeakerBar() {
        guard let item = selectedItem else {
            clearSpeakerSidebar()
            return
        }
        let mergedPath = item.mergedPath
        let transcriptPath = item.transcriptPath
        let hostName = app?.config.hostName
        let generation = UUID()
        speakerLoadGeneration = generation
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let metadata = RecordingMetadataStore.load(from: PathUtils.metaPath(for: mergedPath))
            let registry = self?.app?.pipeline?.speakerRegistry
            let segments = (try? SRTParser.parse(contentsOf: transcriptPath))?.segments ?? []
            let pills = Self.buildPillModels(metadata: metadata, transcriptPath: transcriptPath,
                                            registry: registry, hostName: hostName)
            let individualPills = pills.flatMap { pill in
                pill.transcriptLabels.map { label in
                    PillModel(transcriptLabels: [label], displayName: pill.displayName, isHost: pill.isHost,
                              registryId: pill.registryId, autoMatch: pill.autoMatch, noAuto: pill.noAuto,
                              embedding: pill.labelsMayMixVoices ? nil : metadata?.speakers?[label]?.embedding,
                              isMerged: false, color: pill.color, labelsMayMixVoices: pill.labelsMayMixVoices)
                }
            }
            let model = SpeakerSidebar(pills: segments.isEmpty ? [] : individualPills, segments: segments)
            SpeakerEmbeddingBackfill.runIfNeeded(mergedPath: mergedPath) { [weak self] in
                RecordingContentCache.invalidate(for: mergedPath)
                self?.refreshSpeakerBar()
                self?.loadContentForSelectedTab()
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.selectedItem?.mergedPath == mergedPath,
                      self.speakerLoadGeneration == generation else { return }
                self.speakerSidebarModel = model
                self.speakerSidebarPath = mergedPath
                self.populateSpeakerSidebar()
            }
        }
    }

    // MARK: - Pill Models

    struct PillModel {
        let transcriptLabels: [String]
        let displayName: String
        let isHost: Bool
        let registryId: UUID?
        let autoMatch: (id: UUID, confidence: Float)?
        let noAuto: Bool
        let embedding: [Float]?
        let isMerged: Bool
        let color: String?
        var labelsMayMixVoices = false
    }

    static func buildPillModels(
        metadata: RecordingMetadata?,
        transcriptPath: String? = nil,
        registry: SpeakerRegistering?,
        hostName: String? = nil
    ) -> [PillModel] {
        var speakers: [String: RecordingMetadata.SpeakerMeta] = metadata?.speakers ?? [:]
        supplementSpeakers(&speakers, fromTranscriptAt: transcriptPath)
        let automaticNames = metadata?.allowsAutomaticNames ?? true
        guard !speakers.isEmpty else { return [] }

        var byRegistry: [UUID: [(label: String, meta: RecordingMetadata.SpeakerMeta)]] = [:]
        var unlinked: [(label: String, meta: RecordingMetadata.SpeakerMeta)] = []
        for (label, meta) in speakers {
            if label == "You" { continue }
            if let uuid = meta.registryId, registry?.speaker(byId: uuid) != nil {
                byRegistry[uuid, default: []].append((label, meta))
            } else {
                unlinked.append((label, meta))
            }
        }

        var pills: [PillModel] = []
        if let hostPill = buildHostPill(speakers: speakers, hostName: hostName) {
            pills.append(hostPill)
        }
        pills += buildLinkedPills(byRegistry: byRegistry, registry: registry)
        pills += buildUnlinkedPills(unlinked: unlinked, registry: automaticNames ? registry : nil)

        guard !pills.isEmpty else { return [] }
        guard !automaticNames else { return pills }
        return pills.map { pill in
            guard !pill.isHost else { return pill }
            return PillModel(transcriptLabels: pill.transcriptLabels, displayName: pill.displayName, isHost: false,
                             registryId: pill.registryId, autoMatch: nil, noAuto: pill.noAuto, embedding: nil,
                             isMerged: pill.isMerged, color: pill.color, labelsMayMixVoices: true)
        }
    }

    private static func supplementSpeakers(
        _ speakers: inout [String: RecordingMetadata.SpeakerMeta],
        fromTranscriptAt path: String?
    ) {
        guard let path,
              let result = try? SRTParser.parse(contentsOf: path) else { return }
        for seg in result.segments {
            let label = SRTParser.normalizeSpeakerLabel(seg.speaker)
            if speakers[label] == nil {
                speakers[label] = RecordingMetadata.SpeakerMeta()
            }
        }
    }

    private static func buildHostPill(
        speakers: [String: RecordingMetadata.SpeakerMeta],
        hostName: String?
    ) -> PillModel? {
        guard speakers["You"] != nil else { return nil }
        return PillModel(
            transcriptLabels: ["You"],
            displayName: hostName ?? "You",
            isHost: true,
            registryId: nil,
            autoMatch: nil,
            noAuto: false,
            embedding: nil,
            isMerged: false,
            color: nil
        )
    }

    private static func buildLinkedPills(
        byRegistry: [UUID: [(label: String, meta: RecordingMetadata.SpeakerMeta)]],
        registry: SpeakerRegistering?
    ) -> [PillModel] {
        byRegistry
            // byRegistry values always have ≥1 element (built by grouping)
            // swiftlint:disable:next force_unwrapping
            .sorted(by: { $0.value.first!.label < $1.value.first!.label })
            .compactMap { uuid, entries -> PillModel? in
                let labels = entries.map(\.label).filter { $0 != "You" }
                guard !labels.isEmpty else { return nil }
                var displayName = labels.min().map { Summarizer.humanReadableLabel($0) } ?? "Unknown"
                if let entry = registry?.speaker(byId: uuid), let name = entry.label {
                    displayName = name
                }
                let speakerColor = registry?.speaker(byId: uuid)?.color
                return PillModel(
                    transcriptLabels: labels.sorted(),
                    displayName: displayName,
                    isHost: false,
                    registryId: uuid,
                    autoMatch: nil,
                    noAuto: false,
                    embedding: entries.first?.meta.embedding,
                    isMerged: labels.count > 1,
                    color: speakerColor
                )
            }
    }

    private static func buildUnlinkedPills(
        unlinked: [(label: String, meta: RecordingMetadata.SpeakerMeta)],
        registry: SpeakerRegistering?
    ) -> [PillModel] {
        unlinked
            .sorted(by: { $0.label < $1.label })
            .compactMap { label, meta -> PillModel? in
                guard label != "You" else { return nil }
                var displayName = Summarizer.humanReadableLabel(label)
                var autoMatch: (id: UUID, confidence: Float)?
                var color: String?
                if !meta.noAuto, let registry, let embedding = meta.embedding,
                   let match = registry.matchSpeaker(embedding: embedding),
                   let name = match.entry.label {
                    displayName = name
                    autoMatch = (match.entry.id, match.similarity)
                    color = match.entry.color
                }
                return PillModel(
                    transcriptLabels: [label],
                    displayName: displayName,
                    isHost: false,
                    registryId: nil,
                    autoMatch: autoMatch,
                    noAuto: meta.noAuto,
                    embedding: meta.embedding,
                    isMerged: false,
                    color: color
                )
            }
    }

    // MARK: - Sidebar

    @objc func toggleSpeakerSidebar() {
        speakerSidebarOpen.toggle()
        updateSpeakerBarConstraints(visible: speakerSidebarModel?.groups.isEmpty == false)
    }

    func showSpeakerInSidebar(label: String) {
        let label = SRTParser.normalizeSpeakerLabel(label)
        guard let model = speakerSidebarModel else { return }
        speakerSidebarOpen = true
        if let group = model.groups.first(where: { $0.labels.contains(label) }) {
            if group.isHost {
                hostSpeakerExpanded = true
            } else if let id = group.personID {
                expandedSpeakerIDs.insert(id)
            } else {
                unrecognizedSpeakersExpanded = true
            }
        }
        populateSpeakerSidebar()
        speakerSidebarView?.layoutSubtreeIfNeeded()
        if let row = speakerRowViews[label] {
            row.scrollToVisible(row.bounds)
        }
    }

    private func populateSpeakerSidebar() {
        guard let model = speakerSidebarModel, let stack = speakerSidebarStack,
              let path = speakerSidebarPath else { return }
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        speakerRowViews.removeAll()
        var counts: [String] = []
        if model.recognizedCount > 0 { counts.append("\(model.recognizedCount) recognized") }
        if model.unnamedCount > 0 {
            counts.append("\(model.unnamedCount) unnamed voice\(model.unnamedCount == 1 ? "" : "s")")
        }
        if model.groups.contains(where: { $0.isHost }) { counts.append("You") }
        speakerSummaryLabel?.stringValue = counts.joined(separator: " · ")
        speakerSummaryLabel?.toolTip = speakerSummaryLabel?.stringValue
        for (index, group) in model.groups.enumerated() where group.isHost || group.personID != nil {
            let expanded = group.isHost ? hostSpeakerExpanded : group.personID.map { expandedSpeakerIDs.contains($0) } == true
            let speech = model.speech(labels: group.labels)
            let header = makeSpeakerGroupHeader(group: group, expanded: expanded,
                                                duration: speech.duration, colorIndex: index)
            addSidebarRow(header, to: stack)
            if expanded { addSpeakerLabels(group, model: model, path: path, to: stack) }
        }
        if model.unnamedCount > 0 {
            let button = SpeakerSidebarButton(title: "\(unrecognizedSpeakersExpanded ? "▾" : "▸") Unrecognized (\(model.unnamedCount) labels)",
                                              target: self, action: #selector(toggleUnrecognizedSpeakers))
            button.isBordered = false
            button.alignment = .left
            button.font = .systemFont(ofSize: 12, weight: .medium)
            button.lineBreakMode = .byTruncatingTail
            button.setAccessibilityExpanded(unrecognizedSpeakersExpanded)
            addSidebarRow(button, to: stack)
            if unrecognizedSpeakersExpanded {
                for group in model.groups where !group.isHost && group.personID == nil {
                    addSpeakerLabels(group, model: model, path: path, to: stack)
                }
            }
        }
        updateSpeakerBarConstraints(visible: !model.groups.isEmpty)
    }

    private func makeSpeakerGroupHeader(group: SpeakerSidebar.Group, expanded: Bool,
                                        duration: Double, colorIndex: Int) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.distribution = .fill
        row.spacing = 8
        row.alignment = .centerY
        let pill = group.pills.first
        let name = pill?.displayName ?? "Person"
        let button = SpeakerSidebarButton(title: "", target: self, action: #selector(toggleSpeakerGroup(_:)))
        button.personID = group.personID
        button.isHost = group.isHost
        button.isBordered = false
        button.alignment = .left
        button.lineBreakMode = .byTruncatingTail
        button.toolTip = name
        button.setAccessibilityLabel(name)
        button.setAccessibilityExpanded(expanded)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let color: NSColor
        if group.isHost {
            color = BrandColors.accent
        } else if let hex = pill?.color, let registered = NSColor.fromHex(hex) {
            color = registered
        } else {
            color = NSColor.fromHex(BrandColors.speakerPalette[colorIndex % BrandColors.speakerPalette.count]) ?? .secondaryLabelColor
        }
        let title = NSMutableAttributedString(string: expanded ? "▾  " : "▸  ", attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor
        ])
        title.append(NSAttributedString(string: "●  ", attributes: [
            .font: NSFont.systemFont(ofSize: 9), .foregroundColor: color
        ]))
        title.append(NSAttributedString(string: name, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.labelColor
        ]))
        button.attributedTitle = title
        let time = NSTextField(labelWithString: Self.speakingDuration(duration))
        time.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        time.textColor = .secondaryLabelColor
        time.setContentCompressionResistancePriority(.required, for: .horizontal)
        row.addArrangedSubview(button)
        row.addArrangedSubview(time)
        row.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return row
    }

    private func addSpeakerLabels(_ group: SpeakerSidebar.Group, model: SpeakerSidebar,
                                  path: String, to stack: NSStackView) {
        for pill in group.pills {
            for rawLabel in pill.transcriptLabels {
                let rowPill = PillModel(transcriptLabels: [rawLabel], displayName: pill.displayName,
                    isHost: pill.isHost, registryId: pill.registryId, autoMatch: pill.autoMatch,
                    noAuto: pill.noAuto, embedding: pill.embedding, isMerged: false, color: pill.color,
                    labelsMayMixVoices: pill.labelsMayMixVoices)
                let row = NSStackView()
                row.orientation = .vertical
                row.alignment = .leading
                row.spacing = 5
                row.edgeInsets = NSEdgeInsets(top: 0, left: 22, bottom: 8, right: 0)
                let header = NSStackView()
                header.orientation = .horizontal
                header.distribution = .fill
                let voice = TranscriptRenderer.voiceLabel(rawLabel)
                let label = NSTextField(labelWithString: voice)
                label.font = .systemFont(ofSize: 11, weight: .medium)
                label.lineBreakMode = .byTruncatingTail
                label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                label.setContentHuggingPriority(.defaultLow, for: .horizontal)
                let menu = SpeakerSidebarButton(title: "…", target: self, action: #selector(speakerLabelMenuClicked(_:)))
                menu.pill = rowPill
                menu.mergedPath = path
                menu.isBordered = false
                menu.font = .systemFont(ofSize: 15, weight: .medium)
                menu.setAccessibilityLabel("Actions for \(voice)")
                menu.toolTip = "Actions for \(voice)"
                menu.widthAnchor.constraint(equalToConstant: 24).isActive = true
                header.addArrangedSubview(label)
                header.addArrangedSubview(menu)
                row.addArrangedSubview(header)
                header.widthAnchor.constraint(equalTo: row.widthAnchor, constant: -22).isActive = true
                let speech = model.speech(labels: [rawLabel])
                let detail = NSTextField(labelWithString: "Speaking time: \(Self.speakingDuration(speech.duration))")
                detail.font = .systemFont(ofSize: 10)
                detail.textColor = .secondaryLabelColor
                detail.lineBreakMode = .byTruncatingTail
                row.addArrangedSubview(detail)
                detail.widthAnchor.constraint(lessThanOrEqualTo: row.widthAnchor, constant: -22).isActive = true
                if let start = speech.firstStart {
                    let first = SpeakerSidebarButton(title: "First speech: \(Self.speakerDuration(start))",
                                                     target: self, action: #selector(jumpToSpeakerSpeech(_:)))
                    first.speakerLabel = rawLabel
                    first.speechStart = start
                    first.isBordered = false
                    first.alignment = .left
                    first.font = .systemFont(ofSize: 10)
                    first.contentTintColor = .linkColor
                    row.addArrangedSubview(first)
                }
                if pill.labelsMayMixVoices {
                    row.toolTip = "Automatic names are unavailable because speaker labels may contain more than one person's voice. "
                        + "You can still name labels manually. These labels are not used to learn voice profiles."
                }
                addSidebarRow(row, to: stack)
                speakerRowViews[rawLabel] = row
            }
        }
    }

    private static func speakingDuration(_ seconds: Double) -> String {
        guard seconds > 0 else { return "—" }
        if seconds < 1 { return "<1s" }
        let total = Int(seconds)
        return "\(total / 60)m \(total % 60)s"
    }

    @objc private func toggleUnrecognizedSpeakers() {
        unrecognizedSpeakersExpanded.toggle()
        populateSpeakerSidebar()
    }

    private func addSidebarRow(_ view: NSView, to stack: NSStackView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true
    }

    private static func speakerDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    @objc private func toggleSpeakerGroup(_ sender: SpeakerSidebarButton) {
        if sender.isHost { hostSpeakerExpanded.toggle() } else if let id = sender.personID {
            if expandedSpeakerIDs.contains(id) { expandedSpeakerIDs.remove(id) } else { expandedSpeakerIDs.insert(id) }
        }
        populateSpeakerSidebar()
    }

    @objc private func jumpToSpeakerSpeech(_ sender: SpeakerSidebarButton) {
        if let start = sender.speechStart {
            audioPlayerView.play(from: start)
        }
        guard let label = sender.speakerLabel,
              let encoded = try? JSONSerialization.data(withJSONObject: [label]),
              let json = String(data: encoded, encoding: .utf8) else { return }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        contentWebView.evaluateJavaScript("""
            (() => {
                const label = \(json)[0];
                const row = [...document.querySelectorAll('.segment[data-speaker]')]
                    .find(element => element.dataset.speaker === label);
                if (!row) return;
                clearTimeout(window.speakerFocusTimer);
                document.querySelectorAll('.segment-focus').forEach(element => element.classList.remove('segment-focus'));
                row.scrollIntoView({behavior: \(reduceMotion ? "'instant'" : "'smooth'"), block: 'start'});
                void row.offsetWidth;
                row.classList.add('segment-focus');
                window.speakerFocusTimer = setTimeout(() => row.classList.remove('segment-focus'), 2000);
            })();
            """, completionHandler: nil)
    }

    @objc private func speakerLabelMenuClicked(_ sender: SpeakerSidebarButton) {
        guard let pill = sender.pill, let path = sender.mergedPath else { return }
        let menu = buildSpeakerMenu(pill: pill, mergedPath: path)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
    }

    // MARK: - Menu Construction

    private func buildSpeakerMenu(pill: PillModel, mergedPath: String) -> NSMenu {
        let menu = NSMenu()

        if pill.isHost {
            return buildHostMenu(pill: pill)
        }

        let registry = app?.pipeline?.speakerRegistry

        addMenuHeader(menu, pill: pill)
        addAutoMatchItems(menu, pill: pill, mergedPath: mergedPath)
        addAllowAutoItem(menu, pill: pill, mergedPath: mergedPath)
        addMergeInfoItems(menu, pill: pill, mergedPath: mergedPath)
        addSuggestedMatches(menu, pill: pill, mergedPath: mergedPath, registry: registry)
        addNearDuplicateSuggestions(menu, pill: pill, registry: registry)
        addAssignSubmenu(menu, pill: pill, mergedPath: mergedPath, registry: registry)
        addAssignAsHostItem(menu, pill: pill, mergedPath: mergedPath)
        addNewPersonItem(menu, pill: pill, mergedPath: mergedPath)
        addRemoveAssignmentItems(menu, pill: pill, mergedPath: mergedPath)

        return menu
    }

    private func buildHostMenu(pill: PillModel) -> NSMenu {
        let menu = NSMenu()
        let header = NSMenuItem(title: pill.displayName, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
        let renameItem = NSMenuItem(title: "Rename\u{2026}", action: #selector(renameHost(_:)), keyEquivalent: "")
        renameItem.target = self
        menu.addItem(renameItem)
        return menu
    }

    @objc func renameHost(_: NSMenuItem) {
        let alert = NSAlert()
        alert.messageText = "Rename Host"
        alert.informativeText = "Enter your name:"
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 250, height: 24))
        textField.stringValue = app?.config.hostName ?? ""
        textField.placeholderString = "You"
        alert.accessoryView = textField
        alert.window.initialFirstResponder = textField

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = textField.stringValue.trimmingCharacters(in: .whitespaces)
        app?.setHostName(name.isEmpty ? nil : name)
        RecordingContentCache.invalidate()
        loadContentForSelectedTab()
        refreshSpeakerBar()
        reloadPersons()
    }

    private func addMenuHeader(_ menu: NSMenu, pill: PillModel) {
        if pill.registryId != nil {
            let current = NSMenuItem(title: "✓ \(pill.displayName)", action: nil, keyEquivalent: "")
            current.isEnabled = false
            menu.addItem(current)
            menu.addItem(.separator())
        }
    }

    private func addAutoMatchItems(_ menu: NSMenu, pill: PillModel, mergedPath: String) {
        guard let auto = pill.autoMatch else { return }
        let pct = Int((auto.confidence * 100).rounded())
        let header = NSMenuItem(
            title: "\(pill.displayName) — \(pct)% voice match", action: nil, keyEquivalent: ""
        )
        header.isEnabled = false
        menu.addItem(header)

        let confirm = NSMenuItem(
            title: "Confirm \(pill.displayName)",
            action: #selector(assignToExisting(_:)),
            keyEquivalent: ""
        )
        confirm.target = self
        confirm.representedObject = SpeakerAction(
            transcriptLabel: pill.transcriptLabels.first ?? "",
            mergedPath: mergedPath,
            type: .assign(speakerId: auto.id),
            allLabels: pill.transcriptLabels,
            embedding: pill.embedding
        )
        menu.addItem(confirm)

        let reject = NSMenuItem(
            title: "Not \(pill.displayName)",
            action: #selector(rejectAutoMatch(_:)),
            keyEquivalent: ""
        )
        reject.target = self
        reject.representedObject = SpeakerAction(
            transcriptLabel: pill.transcriptLabels.first ?? "",
            mergedPath: mergedPath,
            type: .rejectAuto,
            allLabels: pill.transcriptLabels
        )
        menu.addItem(reject)
        menu.addItem(.separator())
    }

    private func addAllowAutoItem(_ menu: NSMenu, pill: PillModel, mergedPath: String) {
        guard pill.noAuto, pill.registryId == nil else { return }
        let allow = NSMenuItem(
            title: "Allow auto-match",
            action: #selector(allowAutoMatch(_:)),
            keyEquivalent: ""
        )
        allow.target = self
        allow.representedObject = SpeakerAction(
            transcriptLabel: pill.transcriptLabels.first ?? "",
            mergedPath: mergedPath,
            type: .allowAuto,
            allLabels: pill.transcriptLabels
        )
        menu.addItem(allow)
        menu.addItem(.separator())
    }

    private func addMergeInfoItems(_ menu: NSMenu, pill: PillModel, mergedPath: String) {
        guard pill.isMerged, pill.transcriptLabels.count > 1 else { return }
        let labels = pill.transcriptLabels.map { Summarizer.humanReadableLabel($0) }
        let mergedInfo = NSMenuItem(title: "Merged: \(labels.joined(separator: ", "))", action: nil, keyEquivalent: "")
        mergedInfo.isEnabled = false
        menu.addItem(mergedInfo)
        for tl in pill.transcriptLabels {
            let detachItem = NSMenuItem(
                title: "Detach \(Summarizer.humanReadableLabel(tl))",
                action: #selector(detachSpeaker(_:)),
                keyEquivalent: ""
            )
            detachItem.target = self
            detachItem.representedObject = SpeakerAction(transcriptLabel: tl, mergedPath: mergedPath, type: .detach)
            menu.addItem(detachItem)
        }
        menu.addItem(.separator())
    }

    private func addSuggestedMatches(_ menu: NSMenu, pill: PillModel, mergedPath: String, registry: SpeakerRegistering?) {
        guard pill.registryId == nil, let emb = pill.embedding, let registry else { return }
        let suggested: [(SpeakerEntry, Float)] = registry.allSpeakers().compactMap { entry in
            guard entry.label != nil, !entry.isHost else { return nil }
            guard let sim = entry.bestSimilarity(to: emb) else { return nil }
            return (sim >= 0.50 && sim < SpeakerRegistry.matchThreshold) ? (entry, sim) : nil
        }
        guard !suggested.isEmpty else { return }
        let header = NSMenuItem(title: "Suggested", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for (entry, sim) in suggested.sorted(by: { $0.1 > $1.1 }) {
            let title = "  \(entry.label ?? "?") (\(String(format: "%.2f", sim)))"
            let item = NSMenuItem(title: title, action: #selector(assignToExisting(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = SpeakerAction(
                transcriptLabel: pill.transcriptLabels.first ?? "",
                mergedPath: mergedPath,
                type: .assign(speakerId: entry.id),
                allLabels: pill.transcriptLabels,
                embedding: pill.embedding
            )
            menu.addItem(item)
        }
        menu.addItem(.separator())
    }

    private func addNearDuplicateSuggestions(_ menu: NSMenu, pill: PillModel, registry: SpeakerRegistering?) {
        guard let registryId = pill.registryId,
              let entry = registry?.speaker(byId: registryId),
              let registry else { return }

        let candidates: [(SpeakerEntry, Float)] = registry.allSpeakers().compactMap { other in
            guard other.id != entry.id, !other.isHost else { return nil }
            guard let sim = other.bestSimilarity(to: entry.centroid) else { return nil }
            return sim >= SpeakerRegistry.matchThreshold ? (other, sim) : nil
        }
        guard !candidates.isEmpty else { return }

        menu.addItem(.separator())
        let header = NSMenuItem(title: "Similar speakers", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        for (other, sim) in candidates.sorted(by: { $0.1 > $1.1 }) {
            let name = other.label ?? "Unnamed"
            let pct = Int(sim * 100)
            let title = "  Merge with \(name) (\(pct)%)"
            let item = NSMenuItem(title: title, action: #selector(mergeFromPill(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = SpeakerAction(
                transcriptLabel: pill.transcriptLabels.first ?? "",
                mergedPath: "",
                type: .mergeSpeakers(sourceId: other.id, targetId: entry.id)
            )
            menu.addItem(item)
        }
    }

    private func addAssignSubmenu(_ menu: NSMenu, pill: PillModel, mergedPath: String, registry: SpeakerRegistering?) {
        let assignSubmenu = NSMenu()
        if let registry {
            // filtered to only entries where label != nil
            // swiftlint:disable:next force_unwrapping
            let labeled = registry.allSpeakers().filter { $0.label != nil }.sorted { $0.label! < $1.label! }
            if labeled.isEmpty {
                let empty = NSMenuItem(title: "No persons yet", action: nil, keyEquivalent: "")
                empty.isEnabled = false
                assignSubmenu.addItem(empty)
            } else {
                for entry in labeled {
                    // labeled is filtered to entries where label != nil
                    // swiftlint:disable:next force_unwrapping
                    let item = NSMenuItem(title: entry.label!, action: #selector(assignToExisting(_:)), keyEquivalent: "")
                    item.target = self
                    if entry.id == pill.registryId { item.state = .on }
                    item.representedObject = SpeakerAction(
                        transcriptLabel: pill.transcriptLabels.first ?? "",
                        mergedPath: mergedPath,
                        type: .assign(speakerId: entry.id),
                        allLabels: pill.transcriptLabels,
                        embedding: pill.embedding
                    )
                    assignSubmenu.addItem(item)
                }
            }
        }
        let assignItem = NSMenuItem(title: "Assign to…", action: nil, keyEquivalent: "")
        assignItem.submenu = assignSubmenu
        menu.addItem(assignItem)
    }

    private func addAssignAsHostItem(_ menu: NSMenu, pill: PillModel, mergedPath: String) {
        let hostItem = NSMenuItem(title: "Assign as Host", action: #selector(assignAsHost(_:)), keyEquivalent: "")
        hostItem.target = self
        hostItem.representedObject = SpeakerAction(
            transcriptLabel: pill.transcriptLabels.first ?? "",
            mergedPath: mergedPath,
            type: .assignAsHost,
            allLabels: pill.transcriptLabels
        )
        menu.addItem(hostItem)
    }

    private func addNewPersonItem(_ menu: NSMenu, pill: PillModel, mergedPath: String) {
        let newItem = NSMenuItem(title: "New person…", action: #selector(newPerson(_:)), keyEquivalent: "")
        newItem.target = self
        newItem.representedObject = SpeakerAction(
            transcriptLabel: pill.transcriptLabels.first ?? "",
            mergedPath: mergedPath,
            type: .newPerson,
            allLabels: pill.transcriptLabels,
            embedding: pill.embedding
        )
        menu.addItem(newItem)
    }

    private func addRemoveAssignmentItems(_ menu: NSMenu, pill: PillModel, mergedPath: String) {
        guard pill.registryId != nil else { return }
        menu.addItem(.separator())
        if pill.isMerged {
            let removeAll = NSMenuItem(
                title: "Remove all assignments",
                action: #selector(removeAssignment(_:)),
                keyEquivalent: ""
            )
            removeAll.target = self
            removeAll.representedObject = SpeakerAction(
                transcriptLabel: pill.transcriptLabels.first ?? "",
                mergedPath: mergedPath,
                type: .removeAll,
                allLabels: pill.transcriptLabels
            )
            menu.addItem(removeAll)
        } else {
            let remove = NSMenuItem(
                title: "Remove assignment",
                action: #selector(removeAssignment(_:)),
                keyEquivalent: ""
            )
            remove.target = self
            remove.representedObject = SpeakerAction(
                transcriptLabel: pill.transcriptLabels.first ?? "",
                mergedPath: mergedPath,
                type: .remove
            )
            menu.addItem(remove)
        }
    }

    // MARK: - Menu Actions

    @objc func assignAsHost(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? SpeakerAction,
              case .assignAsHost = action.type else { return }

        let labels = action.allLabels ?? [action.transcriptLabel]
        let mergedPath = action.mergedPath
        let srtPath = PathUtils.transcriptPath(for: mergedPath)

        let alert = NSAlert()
        alert.messageText = "Assign as Host?"
        let speakerName = Summarizer.humanReadableLabel(labels.first ?? "")
        alert.informativeText = "This will relabel \(speakerName) as Host in the transcript and regenerate the summary."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Assign")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            Self.relabelSpeakerAsHost(labels: labels, mergedPath: mergedPath, srtPath: srtPath)

            let summaryPath = PathUtils.summaryPath(for: mergedPath)
            try? FileManager.default.removeItem(atPath: summaryPath)

            DispatchQueue.main.async { [weak self] in
                RecordingContentCache.invalidate(for: mergedPath)
                self?.refreshSpeakerBar()
                self?.loadContentForSelectedTab()
                self?.app?.triggerPipelineScan()
            }
        }
    }

    private static func relabelSpeakerAsHost(labels: [String], mergedPath: String, srtPath: String) {
        let fm = FileManager.default
        let primaryLabel = labels.first ?? ""

        if fm.fileExists(atPath: srtPath),
           var srt = try? String(contentsOfFile: srtPath, encoding: .utf8) {
            let placeholder = "__HOST_SWAP__"
            srt = srt.replacingOccurrences(of: "[You]", with: "[\(placeholder)]")
            for label in labels {
                srt = srt.replacingOccurrences(of: "[\(label)]", with: "[You]")
            }
            srt = srt.replacingOccurrences(of: "[\(placeholder)]", with: "[\(primaryLabel)]")
            try? srt.write(toFile: srtPath, atomically: true, encoding: .utf8)
        }

        RecordingMetadataStore.mutateSpeakers(at: PathUtils.metaPath(for: mergedPath)) { speakers in
            let oldHostMeta = speakers.removeValue(forKey: "You")
            var newHostMeta = RecordingMetadata.SpeakerMeta()
            for label in labels {
                if let existing = speakers.removeValue(forKey: label) {
                    newHostMeta = existing
                }
            }
            speakers["You"] = newHostMeta
            if let oldHost = oldHostMeta {
                speakers[primaryLabel] = oldHost
            }
        }
    }

    @objc func assignToExisting(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? SpeakerAction,
              case .assign(let speakerId) = action.type else { return }

        let labels = action.allLabels ?? [action.transcriptLabel]
        performSpeakerAssignment(
            labels: labels, speakerId: speakerId, mergedPath: action.mergedPath,
            embedding: action.embedding
        )
    }

    @objc func rejectAutoMatch(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? SpeakerAction,
              case .rejectAuto = action.type else { return }

        let labels = action.allLabels ?? [action.transcriptLabel]
        let mergedPath = action.mergedPath
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            RecordingMetadataStore.mutateSpeakers(at: PathUtils.metaPath(for: mergedPath)) { speakers in
                for label in labels {
                    var sm = speakers[label] ?? RecordingMetadata.SpeakerMeta()
                    sm.noAuto = true
                    sm.registryId = nil
                    speakers[label] = sm
                }
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                RecordingContentCache.invalidate(for: mergedPath)
                self.loadContentForSelectedTab()
                self.refreshSpeakerBar()
            }
        }
    }

    @objc func allowAutoMatch(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? SpeakerAction,
              case .allowAuto = action.type else { return }

        let labels = action.allLabels ?? [action.transcriptLabel]
        let mergedPath = action.mergedPath
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            RecordingMetadataStore.mutateSpeakers(at: PathUtils.metaPath(for: mergedPath)) { speakers in
                for label in labels {
                    var sm = speakers[label] ?? RecordingMetadata.SpeakerMeta()
                    sm.noAuto = false
                    speakers[label] = sm
                }
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                RecordingContentCache.invalidate(for: mergedPath)
                self.loadContentForSelectedTab()
                self.refreshSpeakerBar()
            }
        }
    }

    @objc func newPerson(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? SpeakerAction else { return }

        let alert = NSAlert()
        alert.messageText = "New Person"
        alert.informativeText = "Enter the person's name:"
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 250, height: 24))
        textField.placeholderString = "Name"
        alert.accessoryView = textField
        alert.window.initialFirstResponder = textField

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = textField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }

        let labels = action.allLabels ?? [action.transcriptLabel]
        let embedding = action.embedding

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let registry = self?.app?.pipeline?.speakerRegistry else { return }
            let id = registry.addSpeaker(
                embedding: embedding ?? [],
                label: name,
                isHost: false
            )

            DispatchQueue.main.async { [weak self] in
                self?.performSpeakerAssignment(
                    labels: labels, speakerId: id, mergedPath: action.mergedPath, embedding: nil
                )
            }
        }
    }

    @objc func mergeFromPill(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? SpeakerAction,
              case .mergeSpeakers(let sourceId, let targetId) = action.type else { return }
        guard let registry = app?.pipeline?.speakerRegistry else { return }

        let sourceName = registry.speaker(byId: sourceId)?.label ?? "Unnamed"
        let targetName = registry.speaker(byId: targetId)?.label ?? "Unnamed"

        let alert = NSAlert()
        alert.messageText = "Merge \(sourceName) into \(targetName)?"
        alert.informativeText = "This combines their voice profiles and updates all recordings."
        alert.addButton(withTitle: "Merge")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let outputDir = app?.config.resolvedOutputDirectory ?? ""
        DispatchQueue.global(qos: .userInitiated).async {
            registry.mergeSpeakers(from: sourceId, into: targetId)
            SpeakerRegistry.rewriteMetaFiles(replacing: sourceId, with: targetId, in: outputDir)
        }
    }

    @objc func removeAssignment(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? SpeakerAction else { return }

        let labels: [String]
        switch action.type {
        case .removeAll:
            labels = action.allLabels ?? [action.transcriptLabel]
        default:
            labels = [action.transcriptLabel]
        }

        let mergedPath = action.mergedPath
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            RecordingMetadataStore.mutateSpeakers(at: PathUtils.metaPath(for: mergedPath)) { speakers in
                for label in labels {
                    if var sm = speakers[label] {
                        sm.registryId = nil
                        speakers[label] = sm
                    }
                }
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                RecordingContentCache.invalidate(for: mergedPath)
                self.loadContentForSelectedTab()
                self.refreshSpeakerBar()
            }
        }
    }

    @objc func detachSpeaker(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? SpeakerAction,
              case .detach = action.type else { return }

        let label = action.transcriptLabel
        let mergedPath = action.mergedPath

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            RecordingMetadataStore.mutateSpeakers(at: PathUtils.metaPath(for: mergedPath)) { speakers in
                if var sm = speakers[label] {
                    sm.registryId = nil
                    speakers[label] = sm
                }
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                RecordingContentCache.invalidate(for: mergedPath)
                self.loadContentForSelectedTab()
                self.refreshSpeakerBar()
            }
        }
    }

    // MARK: - Assignment

    private func performSpeakerAssignment(
        labels: [String], speakerId: UUID, mergedPath: String, embedding: [Float]?
    ) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            RecordingMetadataStore.mutateSpeakers(at: PathUtils.metaPath(for: mergedPath)) { speakers in
                for label in labels {
                    var sm = speakers[label] ?? RecordingMetadata.SpeakerMeta()
                    sm.registryId = speakerId
                    sm.noAuto = false
                    speakers[label] = sm
                }
            }

            if let embedding, !embedding.isEmpty {
                self?.app?.pipeline?.speakerRegistry?.addFingerprint(id: speakerId, embedding: embedding)
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                RecordingContentCache.invalidate(for: mergedPath)
                self.loadContentForSelectedTab()
                self.refreshSpeakerBar()
            }
        }
    }

    // MARK: - Constraint Management

    func updateSpeakerBarConstraints(visible: Bool) {
        let visible = visible && segmentedControl?.selectedSegment == 1
        speakerBarScrollView?.isHidden = !visible
        contentWebViewTopToSegmented?.isActive = false
        contentWebViewTopToSpeakerBar?.isActive = false
        contentWebViewTopToSegmented?.isActive = !visible
        contentWebViewTopToSpeakerBar?.isActive = visible
        let open = visible && speakerSidebarOpen
        speakerSidebarToggle?.state = open ? .on : .off
        speakerSidebarToggle?.toolTip = open ? "Hide speakers panel" : "Show speakers panel"
        speakerSidebarView?.isHidden = !open
        contentTrailingToSidebar?.isActive = false
        contentTrailingToDetail?.isActive = !open
        contentTrailingToSidebar?.isActive = open
        speakerBarScrollView?.superview?.layoutSubtreeIfNeeded()
    }
}

// MARK: - Speaker Action

class SpeakerAction: NSObject {
    let transcriptLabel: String
    let mergedPath: String
    let type: ActionType
    let allLabels: [String]?
    let embedding: [Float]?

    enum ActionType {
        case assign(speakerId: UUID)
        case assignAsHost
        case newPerson
        case rejectAuto
        case allowAuto
        case remove
        case removeAll
        case detach
        case mergeSpeakers(sourceId: UUID, targetId: UUID)
    }

    init(
        transcriptLabel: String,
        mergedPath: String,
        type: ActionType,
        allLabels: [String]? = nil,
        embedding: [Float]? = nil
    ) {
        self.transcriptLabel = transcriptLabel
        self.mergedPath = mergedPath
        self.type = type
        self.allLabels = allLabels
        self.embedding = embedding
    }
}

private final class SpeakerSidebarStackView: NSStackView {
    override var isFlipped: Bool { true }
}

private final class SpeakerSidebarButton: NSButton {
    override func mouseDown(with event: NSEvent) {
        alphaValue = 0.55
        super.mouseDown(with: event)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            alphaValue = 1
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                animator().alphaValue = 1
            }
        }
    }

    var isHost = false
    var pill: RecordingManagerWindow.PillModel?
    var mergedPath: String?
    var personID: UUID?
    var speakerLabel: String?
    var speechStart: TimeInterval?
}
