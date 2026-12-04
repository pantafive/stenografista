import AppKit
import FluidAudio

// MARK: - Speaker Bar

extension RecordingManagerWindow {
    // MARK: - Build

    func buildSpeakerSidebar() -> NSView {
        let panel = NSView()
        panel.translatesAutoresizingMaskIntoConstraints = false
        let stack = SpeakerSidebarStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 14, bottom: 12, right: 14)
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = stack
        panel.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: panel.topAnchor),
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
        return panel
    }

    func clearSpeakerSidebar() {
        speakerLoadGeneration = UUID()
        speakerSidebarModel = nil
        speakerSidebarPath = nil
        speakerRowViews.removeAll()
        speakerLinkUndo = nil
        speakerSidebarStack?.arrangedSubviews.forEach { $0.removeFromSuperview() }
        updateSpeakerBarConstraints(visible: false)
    }

    func refreshSpeakerBar(then completion: (() -> Void)? = nil) {
        guard let item = selectedItem else {
            clearSpeakerSidebar()
            return
        }
        let mergedPath = item.mergedPath
        if speakerLinkUndo?.mergedPath != mergedPath { speakerLinkUndo = nil }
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
                    pill.only(label, embedding: pill.labelsMayMixVoices ? nil : metadata?.speakers?[label]?.embedding,
                              callName: metadata?.speakers?[label]?.callName ?? pill.callName)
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
                completion?()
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
        var callName: String?
        var suggestedPerson: SpeakerEntry?

        func only(_ label: String, embedding: [Float]?, callName: String?) -> Self {
            var pill = Self(transcriptLabels: [label], displayName: displayName, isHost: isHost,
                                 registryId: registryId, autoMatch: autoMatch, noAuto: noAuto, embedding: embedding,
                                 isMerged: false, color: color, labelsMayMixVoices: labelsMayMixVoices)
            pill.callName = callName
            pill.suggestedPerson = suggestedPerson
            return pill
        }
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
        pills += buildUnlinkedPills(unlinked: unlinked, registry: automaticNames ? registry : nil, taken: Set(byRegistry.keys))

        guard !pills.isEmpty else { return [] }
        guard !automaticNames else { return pills }
        return pills.map { pill in
            guard !pill.isHost else { return pill }
            var anonymous = PillModel(transcriptLabels: pill.transcriptLabels, displayName: pill.displayName, isHost: false,
                                      registryId: pill.registryId, autoMatch: nil, noAuto: pill.noAuto, embedding: nil,
                                      isMerged: pill.isMerged, color: pill.color, labelsMayMixVoices: true)
            anonymous.callName = pill.callName
            return anonymous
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
                var pill = PillModel(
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
                pill.callName = entries.count == 1 ? entries.first?.meta.callName : nil
                return pill
            }
    }

    private static func buildUnlinkedPills(
        unlinked: [(label: String, meta: RecordingMetadata.SpeakerMeta)],
        registry: SpeakerRegistering?,
        taken: Set<UUID>
    ) -> [PillModel] {
        unlinked
            .sorted(by: { $0.label < $1.label })
            .compactMap { label, meta -> PillModel? in
                guard label != "You" else { return nil }
                if let callName = meta.callName {
                    return callPill(label: label, callName: callName, meta: meta, registry: registry, taken: taken)
                }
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

    private static func callPill(
        label: String, callName: String, meta: RecordingMetadata.SpeakerMeta, registry: SpeakerRegistering?, taken: Set<UUID>
    ) -> PillModel {
        var pill = PillModel(
            transcriptLabels: [label], displayName: callName, isHost: false, registryId: nil, autoMatch: nil,
            noAuto: meta.noAuto, embedding: meta.embedding, isMerged: false, color: nil
        )
        pill.callName = callName
        if !meta.noAuto, let registry {
            pill.suggestedPerson = CallVoiceEnrollment.suggestion(
                forCallName: callName, embedding: meta.embedding, taken: taken, registry: registry
            )
        }
        return pill
    }

    // MARK: - Sidebar

    @objc func toggleSpeakerSidebar() {
        speakerSidebarOpen.toggle()
        updateSpeakerBarConstraints(visible: true)
    }

    func showSpeakerInSidebar(label: String) {
        let label = SRTParser.normalizeSpeakerLabel(label)
        speakerSidebarOpen = true
        selectInspectorPane(0)
        updateSpeakerBarConstraints(visible: true)
        speakerSidebarView?.layoutSubtreeIfNeeded()
        guard let row = speakerRowViews[label] else { return }
        row.scrollToVisible(row.bounds)
        Self.flash(row)
    }

    private static func flash(_ view: NSView) {
        view.wantsLayer = true
        view.layer?.cornerRadius = 8
        view.layer?.backgroundColor = Palette.accent.withAlphaComponent(0.16).cgColor
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.0 : 1.6
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.4) {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration == 0 ? 0 : 0.4
                view.layer?.backgroundColor = NSColor.clear.cgColor
            }
        }
    }

    private func populateSpeakerSidebar() {
        guard let model = speakerSidebarModel, let stack = speakerSidebarStack,
              let path = speakerSidebarPath else { return }
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        speakerRowViews.removeAll()
        updateDetailMeta()
        updateInfoPane()
        if let undo = speakerLinkUndo, undo.mergedPath == path {
            addSidebarRow(makeUndoRow(undo), to: stack)
        }
        let known = model.groups.enumerated().filter { $0.element.isHost || $0.element.personID != nil }
        if !known.isEmpty {
            addSidebarRow(Self.sectionLabel("People \u{00B7} \(known.count)"), to: stack)
            for (index, group) in known {
                addSidebarRow(makePersonRow(group: group, model: model, path: path, colorIndex: index), to: stack)
            }
        }
        let others = model.groups.filter { !$0.isHost && $0.personID == nil }
            .flatMap { group in group.pills.flatMap { pill in pill.transcriptLabels.map { (pill, $0) } } }
        let speaking = others.filter { model.speech(labels: [$0.1]).firstStart != nil }
        let silent = others.filter { model.speech(labels: [$0.1]).firstStart == nil }
        speakerOtherLabels = speaking.map(\.1)
        if !others.isEmpty {
            addSidebarRow(Self.sectionLabel("Others \u{00B7} \(others.count)"), to: stack)
            for (pill, label) in speaking {
                addSidebarRow(makeVoiceRow(pill: pill, label: label, model: model, path: path), to: stack)
            }
            if !silent.isEmpty {
                let title = silentSpeakersExpanded ? "Hide Speakers Without Lines" : "\(silent.count) more without lines"
                let toggle = NSButton(title: title, target: self, action: #selector(toggleSilentSpeakers))
                toggle.isBordered = false
                toggle.font = .systemFont(ofSize: 11)
                toggle.contentTintColor = .secondaryLabelColor
                addSidebarRow(toggle, to: stack)
                if silentSpeakersExpanded {
                    for (pill, label) in silent {
                        addSidebarRow(makeVoiceRow(pill: pill, label: label, model: model, path: path), to: stack)
                    }
                }
            }
        }
        if let meta = RecordingMetadataStore.load(from: PathUtils.metaPath(for: path)),
           let browser = meta.sourceApp?.bundleID,
           BrowserExtensionOffer.shouldOfferHint(sourceBundleID: browser, speakersFromCall: meta.speakersFromCall) {
            if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(14, after: last) }
            addSidebarRow(makeExtensionHintRow(browserBundleID: browser), to: stack)
        }
        if model.groups.isEmpty {
            let empty = NSTextField(wrappingLabelWithString: "No speakers yet.")
            empty.font = .systemFont(ofSize: 12)
            empty.textColor = .tertiaryLabelColor
            addSidebarRow(empty, to: stack)
        }
    }

    @objc private func toggleSilentSpeakers() {
        silentSpeakersExpanded.toggle()
        populateSpeakerSidebar()
    }

    private static func sectionLabel(_ text: String) -> NSView {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .tertiaryLabelColor
        let box = NSView()
        label.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            label.topAnchor.constraint(equalTo: box.topAnchor, constant: 12),
            label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -4)
        ])
        return box
    }

    private func groupColor(_ group: SpeakerSidebar.Group, index: Int) -> NSColor {
        guard group.isHost else { return DetailText.speakerColor(hex: group.pills.first?.color, index: index) }
        return DetailText.speakerColor(hex: app?.pipeline?.speakerRegistry?.allSpeakers().first(where: \.isHost)?.color, index: 0)
    }

    private func makePersonRow(group: SpeakerSidebar.Group, model: SpeakerSidebar, path: String, colorIndex: Int) -> NSView {
        let pill = group.pills.first
        let name = pill?.displayName ?? "Person"
        let speech = model.speech(labels: group.labels)
        let row = SpeakerSidebarButton(title: "", target: self, action: #selector(jumpToSpeakerSpeech(_:)))
        row.isBordered = false
        row.speakerLabel = speech.firstLabel ?? group.labels.first
        row.speechStart = speech.firstStart
        row.menu = personMenu(group: group, path: path)
        row.toolTip = "Jump to the first line. Right-click for actions."
        row.setAccessibilityLabel(name)
        let avatar = AvatarView(text: String(name.prefix(1)).uppercased(), color: groupColor(group, index: colorIndex))
        let nameLabel = NSTextField(labelWithString: name)
        nameLabel.font = .systemFont(ofSize: 13)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var lines: [NSView] = [nameLabel]
        let subtitle = group.isHost ? "You" : pill?.autoMatch != nil && pill?.registryId == nil ? "By voice" : nil
        if let subtitle {
            let hint = NSTextField(labelWithString: subtitle)
            hint.font = .systemFont(ofSize: 11)
            hint.textColor = .secondaryLabelColor
            lines.append(hint)
        }
        let column = NSStackView(views: lines)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 1
        column.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var views: [NSView] = [avatar, column]
        let callNames = group.pills.compactMap(\.callName).filter { $0 != name }
        if !callNames.isEmpty {
            row.toolTip = "Named \(callNames.map { "\u{201C}\($0)\u{201D}" }.joined(separator: ", ")) in this call. "
                + "Right-click for actions."
        }
        let time = NSTextField(labelWithString: Self.speakerDuration(speech.duration))
        time.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        time.textColor = .secondaryLabelColor
        time.setContentCompressionResistancePriority(.required, for: .horizontal)
        views += [NSView(), time]
        let content = NSStackView(views: views)
        content.orientation = .horizontal
        content.spacing = 8
        content.alignment = .centerY
        content.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(content)
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: lines.count > 1 ? 40 : 30),
            content.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 2),
            content.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -2),
            content.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        for label in group.labels { speakerRowViews[label] = row }
        return row
    }

    private func personMenu(group: SpeakerSidebar.Group, path: String) -> NSMenu {
        let pills = group.pills.flatMap { pill in pill.transcriptLabels.map { Self.single(pill, label: $0) } }
        guard pills.count > 1 else {
            return pills.first.map { buildSpeakerMenu(pill: $0, mergedPath: path) } ?? NSMenu()
        }
        let menu = NSMenu()
        for pill in pills {
            let item = NSMenuItem(title: DetailText.voiceLabel(pill.transcriptLabels[0]), action: nil, keyEquivalent: "")
            item.submenu = buildSpeakerMenu(pill: pill, mergedPath: path)
            menu.addItem(item)
        }
        return menu
    }

    private static func single(_ pill: PillModel, label: String) -> PillModel {
        pill.only(label, embedding: pill.embedding, callName: pill.callName)
    }

    private func suggestion(for pill: PillModel) -> (entry: SpeakerEntry, similarity: Float)? {
        guard pill.registryId == nil, !pill.labelsMayMixVoices, let embedding = pill.embedding,
              let registry = app?.pipeline?.speakerRegistry else { return nil }
        return registry.allSpeakers().compactMap { entry -> (SpeakerEntry, Float)? in
            guard entry.label != nil, !entry.isHost, let similarity = entry.bestSimilarity(to: embedding),
                  similarity >= 0.5 else { return nil }
            return (entry, similarity)
        }.max { $0.1 < $1.1 }
    }

    private func makeVoiceRow(pill: PillModel, label: String, model: SpeakerSidebar, path: String) -> NSView {
        let rowPill = Self.single(pill, label: label)
        let speech = model.speech(labels: [label])
        let voice = DetailText.voiceLabel(label)
        let number = voice.hasPrefix("Voice ") ? String(voice.dropFirst(6)) : String(voice.prefix(1))
        let name = rowPill.callName ?? voice
        let menu = buildSpeakerMenu(pill: rowPill, mergedPath: path, naming: true)
        let row = SpeakerSidebarButton(title: "", target: self, action: #selector(jumpToSpeakerSpeech(_:)))
        row.isBordered = false
        row.speakerLabel = label
        row.speechStart = speech.firstStart
        row.menu = menu
        row.setAccessibilityLabel(name)
        let initial = rowPill.callName.map { String($0.prefix(1)).uppercased() } ?? number
        let avatar = AvatarView(text: initial, color: DetailText.speakerColor(hex: nil, index: Int(number).map { $0 - 1 } ?? 0))
        let title = NSTextField(labelWithString: name)
        title.font = .systemFont(ofSize: 13)
        title.lineBreakMode = .byTruncatingTail
        var lines: [NSView] = [title]
        let suggested = rowPill.suggestedPerson ?? (rowPill.callName == nil ? suggestion(for: rowPill)?.entry : nil)
        if let suggested, let suggestedName = suggested.label {
            let hint = SpeakerSuggestionButton(title: "\(suggestedName)?", target: self, action: #selector(suggestionClicked(_:)))
            hint.speakerLabel = label
            hint.personId = suggested.id
            hint.isBordered = false
            hint.font = .systemFont(ofSize: 11, weight: .medium)
            hint.contentTintColor = Palette.accent
            hint.lineBreakMode = .byTruncatingTail
            hint.toolTip = "Choose who this is"
            hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            lines.append(hint)
        }
        let column = NSStackView(views: lines)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 1
        column.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let time = NSTextField(labelWithString: Self.speakerDuration(speech.duration))
        time.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        time.textColor = .secondaryLabelColor
        time.setContentCompressionResistancePriority(.required, for: .horizontal)
        let more = CircleButton(side: 22, style: .neutral, symbolPointSize: 11, weight: .semibold)
        more.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)
        more.target = self
        more.action = #selector(showOwnMenu(_:))
        more.menu = menu
        more.toolTip = "Who Is This?"
        more.setAccessibilityLabel("Actions for \(name)")
        let content = NSStackView(views: [avatar, column, NSView(), time, more])
        content.orientation = .horizontal
        content.spacing = 8
        content.alignment = .centerY
        content.setCustomSpacing(6, after: time)
        content.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(content)
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: lines.count > 1 ? 40 : 30),
            content.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 2),
            content.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -2),
            content.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        row.hoverAccessory = more
        row.toolTip = pill.labelsMayMixVoices
            ? "Automatic names are unavailable because speaker labels may contain more than one person's voice. "
            + "You can still name labels manually. These labels are not used to learn voice profiles."
            : "Jump to the first line. Right-click to choose who this is."
        speakerRowViews[label] = row
        return row
    }

    @objc private func showOwnMenu(_ sender: NSButton) {
        sender.menu?.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    private func addSidebarRow(_ view: NSView, to stack: NSStackView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true
    }

    private static func speakerDuration(_ seconds: Double) -> String {
        DetailText.timeText(seconds)
    }

    @objc private func jumpToSpeakerSpeech(_ sender: SpeakerSidebarButton) {
        jumpToSpeaker(label: sender.speakerLabel, start: sender.speechStart)
    }

    func jumpToSpeaker(label: String?, start: TimeInterval?) {
        if let start, audioPlayerView.isHidden == false {
            audioPlayerView.play(from: start)
        }
        guard let label else { return }
        if detailTab != 1 {
            pendingSpeakerJump = label
            segmentedControl.selectedSegment = 1
            loadContentForSelectedTab()
        } else {
            scrollTranscript(to: label)
        }
    }

    // MARK: - Menu Construction

    private func buildSpeakerMenu(pill: PillModel, mergedPath: String, naming: Bool = false) -> NSMenu {
        if pill.isHost {
            return buildHostMenu(pill: pill)
        }
        let menu = NSMenu()
        let registry = app?.pipeline?.speakerRegistry
        let label = pill.transcriptLabels.first ?? ""

        if naming {
            addChoosePersonItem(menu, label: label, mergedPath: mergedPath, title: "Who Is This?\u{2026}")
            addNewPersonItem(
                menu, pill: pill, mergedPath: mergedPath,
                title: pill.callName.map { "New Person \u{201C}\($0)\u{201D}\u{2026}" } ?? "New Person\u{2026}"
            )
            if pill.callName == nil {
                menu.addItem(.separator())
                addAssignAsHostItem(menu, pill: pill, mergedPath: mergedPath)
            }
            addAllowAutoItem(menu, pill: pill, mergedPath: mergedPath)
            return menu
        }

        if let personId = pill.registryId {
            if let callName = pill.callName, callName != pill.displayName {
                let header = NSMenuItem(title: "Named \u{201C}\(callName)\u{201D} in this call", action: nil, keyEquivalent: "")
                header.isEnabled = false
                menu.addItem(header)
            }
            let notHere = NSMenuItem(title: "Not \(pill.displayName) in This Recording",
                                     action: #selector(rejectAutoMatch(_:)), keyEquivalent: "")
            notHere.target = self
            notHere.representedObject = SpeakerAction(
                transcriptLabel: label, mergedPath: mergedPath, type: .rejectAuto, allLabels: pill.transcriptLabels
            )
            menu.addItem(notHere)
            if let callName = pill.callName,
               registry?.speaker(byId: personId)?.callNames
               .contains(where: { SpeakerRegistry.callNameKey($0) == SpeakerRegistry.callNameKey(callName) }) == true {
                let someoneElse = NSMenuItem(title: "\u{201C}\(callName)\u{201D} Is Someone Else\u{2026}",
                                             action: #selector(callNameIsSomeoneElse(_:)), keyEquivalent: "")
                someoneElse.target = self
                someoneElse.representedObject = SpeakerAction(
                    transcriptLabel: label, mergedPath: mergedPath,
                    type: .reassignCallName(personId: personId, callName: callName)
                )
                menu.addItem(someoneElse)
            }
            addChoosePersonItem(menu, label: label, mergedPath: mergedPath, title: "Change Person\u{2026}")
            menu.addItem(.separator())
            let show = NSMenuItem(title: "Show in People", action: #selector(showPersonInPeople(_:)), keyEquivalent: "")
            show.target = self
            show.representedObject = SpeakerAction(transcriptLabel: label, mergedPath: mergedPath, type: .showInPeople(personId: personId))
            menu.addItem(show)
            addMergeInfoItems(menu, pill: pill, mergedPath: mergedPath)
            addNearDuplicateSuggestions(menu, pill: pill, registry: registry)
            return menu
        }

        addAutoMatchItems(menu, pill: pill, mergedPath: mergedPath)
        addChoosePersonItem(menu, label: label, mergedPath: mergedPath, title: "Change Person\u{2026}")
        addAssignAsHostItem(menu, pill: pill, mergedPath: mergedPath)
        return menu
    }

    private func addChoosePersonItem(_ menu: NSMenu, label: String, mergedPath: String, title: String) {
        let item = NSMenuItem(title: title, action: #selector(choosePersonFromMenu(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = SpeakerAction(transcriptLabel: label, mergedPath: mergedPath, type: .choosePerson)
        menu.addItem(item)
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
        let alert = NSAlert.branded()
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

    private func addAssignSubmenu(
        _ menu: NSMenu, pill: PillModel, mergedPath: String, registry: SpeakerRegistering?, title: String = "Assign to\u{2026}"
    ) {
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
        let assignItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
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

    private func addNewPersonItem(_ menu: NSMenu, pill: PillModel, mergedPath: String, title: String = "New person\u{2026}") {
        let newItem = NSMenuItem(title: title, action: #selector(newPerson(_:)), keyEquivalent: "")
        newItem.target = self
        newItem.representedObject = SpeakerAction(
            transcriptLabel: pill.transcriptLabels.first ?? "",
            mergedPath: mergedPath,
            type: .newPerson,
            allLabels: pill.transcriptLabels,
            embedding: pill.labelsMayMixVoices ? nil : pill.embedding,
            suggestedName: pill.callName
        )
        menu.addItem(newItem)
    }

    // MARK: - Menu Actions

    @objc func assignAsHost(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? SpeakerAction,
              case .assignAsHost = action.type else { return }

        let labels = action.allLabels ?? [action.transcriptLabel]
        let mergedPath = action.mergedPath
        let srtPath = PathUtils.transcriptPath(for: mergedPath)

        let alert = NSAlert.branded()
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
        createPerson(labels: action.allLabels ?? [action.transcriptLabel], mergedPath: action.mergedPath,
                     embedding: action.embedding, suggestedName: action.suggestedName)
    }

    @objc func mergeFromPill(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? SpeakerAction,
              case .mergeSpeakers(let sourceId, let targetId) = action.type else { return }
        guard let registry = app?.pipeline?.speakerRegistry else { return }

        let sourceName = registry.speaker(byId: sourceId)?.label ?? "Unnamed"
        let targetName = registry.speaker(byId: targetId)?.label ?? "Unnamed"

        let alert = NSAlert.branded()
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

    func performSpeakerAssignment(
        labels: [String], speakerId: UUID, mergedPath: String, embedding: [Float]?
    ) {
        let directory = cachedConfig.resolvedOutputDirectory
        speakerLinkUndo = nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let previous = SpeakerLinkUndo.assign(labels, to: speakerId, mergedPath: mergedPath)

            if let registry = self?.app?.pipeline?.speakerRegistry {
                if let embedding, !embedding.isEmpty {
                    registry.addFingerprint(id: speakerId, embedding: embedding)
                }
                let result = CallVoiceEnrollment.linkAssignedLabels(
                    labels, mergedPath: mergedPath, personId: speakerId, registry: registry, recordingsDirectory: directory
                )
                let personName = registry.speaker(byId: speakerId)?.label ?? "This person"
                DispatchQueue.main.async { [weak self] in
                    self?.speakerLinkUndo = SpeakerLinkUndo(
                        mergedPath: mergedPath, previous: previous, personId: speakerId, personName: personName, result: result
                    )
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

    // MARK: - Constraint Management

    func updateSpeakerBarConstraints(visible _: Bool) {
        guard let inspector = inspectorItem else { return }
        let collapsed = !(speakerSidebarOpen && currentTab.showsMediaDetail)
        if inspector.isCollapsed != collapsed {
            let listWidth = librarySplit?.splitViewItems.first?.viewController.view.frame.width
            inspector.isCollapsed = collapsed
            if let listWidth, let split = librarySplit?.splitView {
                split.layoutSubtreeIfNeeded()
                split.setPosition(listWidth, ofDividerAt: 0)
            }
        }
        updateStatusLayout()
    }
}

// MARK: - Speaker Action

class SpeakerAction: NSObject {
    let transcriptLabel: String
    let mergedPath: String
    let type: ActionType
    let allLabels: [String]?
    let embedding: [Float]?
    let suggestedName: String?

    enum ActionType {
        case assign(speakerId: UUID)
        case assignAsHost
        case newPerson
        case rejectAuto
        case allowAuto
        case detach
        case mergeSpeakers(sourceId: UUID, targetId: UUID)
        case choosePerson
        case reassignCallName(personId: UUID, callName: String)
        case showInPeople(personId: UUID)
    }

    init(
        transcriptLabel: String,
        mergedPath: String,
        type: ActionType,
        allLabels: [String]? = nil,
        embedding: [Float]? = nil,
        suggestedName: String? = nil
    ) {
        self.transcriptLabel = transcriptLabel
        self.mergedPath = mergedPath
        self.type = type
        self.allLabels = allLabels
        self.embedding = embedding
        self.suggestedName = suggestedName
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
    var speakerLabel: String?
    var speechStart: TimeInterval?
    var hoverAccessory: NSView? {
        didSet {
            hoverAccessory?.isHidden = true
            updateTrackingAreas()
        }
    }

    private var hoverArea: NSTrackingArea?
    private var isHovered = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        hoverArea = nil
        guard hoverAccessory != nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with _: NSEvent) {
        setHovered(true)
    }

    override func mouseExited(with _: NSEvent) {
        setHovered(false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if isHovered { setHovered(true) }
    }

    private func setHovered(_ hovered: Bool) {
        isHovered = hovered
        hoverAccessory?.isHidden = !hovered
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = hovered ? Palette.fill.cgColor : NSColor.clear.cgColor
        }
    }
}

final class AvatarView: NSView {
    private let label = NSTextField(labelWithString: "")
    private let color: NSColor
    var ring = false {
        didSet { needsDisplay = true }
    }

    init(text: String, color: NSColor, size: CGFloat = 22) {
        self.color = color
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = size / 2
        label.stringValue = text
        label.font = .systemFont(ofSize: size * 0.48, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("AvatarView is built in code only")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = color.cgColor
        layer?.borderWidth = ring ? 2 : 0
        layer?.borderColor = NSColor.white.cgColor
        let rgb = color.usingColorSpace(.sRGB)
        let luminance = 0.299 * (rgb?.redComponent ?? 0) + 0.587 * (rgb?.greenComponent ?? 0) + 0.114 * (rgb?.blueComponent ?? 0)
        label.textColor = luminance > 0.72 ? NSColor.black.withAlphaComponent(0.7) : .white
    }
}

final class GroupBoxView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("GroupBoxView is built in code only")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Palette.group.cgColor
            layer?.borderColor = Palette.separator.cgColor
        }
    }
}
