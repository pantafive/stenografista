import AppKit

// MARK: - NSTableViewDataSource

extension RecordingManagerWindow: NSTableViewDataSource {
    // MARK: Drop to import

    public func tableView(
        _ tableView: NSTableView, validateDrop info: NSDraggingInfo,
        proposedRow _: Int, proposedDropOperation _: NSTableView.DropOperation
    ) -> NSDragOperation {
        guard currentTab.showsMediaDetail,
              !isImportingMedia,
              !MediaImportPanel.fileURLs(from: info.draggingPasteboard).isEmpty else { return [] }
        tableView.setDropRow(-1, dropOperation: .on)
        return .copy
    }

    public func tableView(
        _: NSTableView, acceptDrop info: NSDraggingInfo,
        row _: Int, dropOperation _: NSTableView.DropOperation
    ) -> Bool {
        let urls = MediaImportPanel.fileURLs(from: info.draggingPasteboard)
        guard currentTab.showsMediaDetail, !urls.isEmpty, !isImportingMedia else { return false }
        importMedia(urls)
        return true
    }

    public func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === personsTableView { return personRows.count }
        return cachedSections.reduce(0) { $0 + 1 + $1.items.count }
    }

    func rebuildSections() {
        var sections: [(header: String, items: [RecordingItem])] = []
        var currentHeader: String?
        var currentItems: [RecordingItem] = []

        for item in filteredItems {
            let header = item.group.title
            if header != currentHeader {
                if let h = currentHeader {
                    sections.append((h, currentItems))
                }
                currentHeader = header
                currentItems = [item]
            } else {
                currentItems.append(item)
            }
        }
        if let h = currentHeader {
            sections.append((h, currentItems))
        }
        cachedSections = sections
    }

    enum RowContent {
        case header(String)
        case item(RecordingItem, itemIndex: Int)
    }

    func rowContent(at row: Int) -> RowContent? {
        let sections = cachedSections
        var current = 0
        var itemIndex = 0
        for section in sections {
            if current == row { return .header(section.header) }
            current += 1
            for item in section.items {
                if current == row { return .item(item, itemIndex: itemIndex) }
                current += 1
                itemIndex += 1
            }
        }
        return nil
    }
}

// MARK: - NSTableViewDelegate

extension RecordingManagerWindow: NSTableViewDelegate {
    static let headerCellID = NSUserInterfaceItemIdentifier("RecordingHeaderCell")
    static let itemCellID = NSUserInterfaceItemIdentifier("RecordingItemCell")

    public func tableView(_ tableView: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        if tableView === personsTableView {
            return personsViewFor(row: row)
        }
        guard let content = rowContent(at: row) else { return nil }

        switch content {
        case .header(let title):
            let cell = NSTextField(labelWithString: title.uppercased())
            cell.font = Typography.sectionHeader
            cell.textColor = .secondaryLabelColor
            let container = NSView()
            container.identifier = Self.headerCellID
            cell.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(cell)
            NSLayoutConstraint.activate([
                cell.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: Spacing.large),
                cell.centerYAnchor.constraint(equalTo: container.centerYAnchor)
            ])
            return container

        case .item(let item, _):
            let state = pipelineState(for: item)
            if let cell = tableView.makeView(withIdentifier: Self.itemCellID, owner: self) as? RecordingCellView {
                cell.configure(with: item, state: state)
                return cell
            }
            let cell = RecordingCellView()
            cell.identifier = Self.itemCellID
            cell.configure(with: item, state: state)
            return cell
        }
    }

    func pipelineState(for item: RecordingItem) -> RecordingCellView.PipelineState {
        let path = item.mergedPath
        let status = app?.pipeline?.cachedStatus
        if let status, status.currentMergedPath == path, status.isBusy {
            return (status.isTranscribing || status.isMerging) ? .transcribing : .summarizing
        }
        if let status, status.cancelledPaths.contains(path) {
            return .cancelled
        }
        if let status, status.queuedResummarizePaths.contains(path) {
            return .waitingForMemory
        }
        if let status, status.queuedRetranscribePaths.contains(path) {
            return .queuedTranscription
        }
        if item.hasTranscript, item.hasSummary {
            return .done
        }
        if item.processingTerminal == .noSpeech {
            return .noSpeech
        }
        if item.processingTerminal == .failed || (status?.failedPaths.contains(path) ?? false) {
            return .failed
        }
        if item.hasTranscript {
            return (status?.summaryMemoryAvailable ?? true) ? .queuedSummary : .waitingForMemory
        }
        return (status?.transcriptionMemoryAvailable ?? true) ? .queuedTranscription : .waitingForMemory
    }

    public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if tableView === personsTableView {
            guard row < personRows.count else { return Metrics.personRow }
            switch personRows[row] {
            case .unnamedHeader: return Metrics.personHeader
            default: return Metrics.personRow
            }
        }
        guard let content = rowContent(at: row) else { return Metrics.rowItem }
        switch content {
        case .header: return Metrics.rowHeader
        case .item: return Metrics.rowItem
        }
    }

    public func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if tableView === personsTableView { return false }
        guard let content = rowContent(at: row) else { return false }
        if case .header = content { return true }
        return false
    }

    public func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if tableView === personsTableView {
            guard row < personRows.count else { return false }
            switch personRows[row] {
            case .unnamedHeader: return false
            default: return true
            }
        }
        guard let content = rowContent(at: row) else { return false }
        if case .item = content { return true }
        return false
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isReloadingMediaList, (notification.object as? NSTableView) !== personsTableView else { return }
        let row = tableView.selectedRow
        guard row >= 0, let content = rowContent(at: row) else {
            updateSelection(itemIndex: -1)
            return
        }
        guard case .item(let item, let itemIndex) = content else { return }
        if currentTab == .persons {
            openRecording(item.mergedPath)
            return
        }
        updateSelection(itemIndex: itemIndex)
    }

    // MARK: - Persons Table

    private static let personCellID = NSUserInterfaceItemIdentifier("PersonCell")
    private static let unnamedHeaderCellID = NSUserInterfaceItemIdentifier("UnnamedHeaderCell")

    func personsViewFor(row: Int) -> NSView? {
        guard row < personRows.count else { return nil }
        let personRow = personRows[row]

        switch personRow {
        case .unnamedHeader(let count):
            return makeUnnamedHeaderCell(count: count)
        case .host(let entry):
            return makePersonCell(entry: entry, row: row, isHost: true)
        case .named(let entry):
            return makePersonCell(entry: entry, row: row, isHost: false)
        case .unnamed(let entry):
            return makePersonCell(entry: entry, row: row, isHost: false)
        }
    }

    private func makePersonCell(entry: SpeakerEntry, row: Int, isHost: Bool) -> NSView {
        let container = NSView()
        container.identifier = Self.personCellID

        let checkbox = NSButton(checkboxWithTitle: "", target: self, action: #selector(personCheckboxToggled(_:)))
        checkbox.state = filteredPersonIds.contains(entry.id) ? .on : .off
        checkbox.tag = row
        checkbox.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(checkbox)

        let dot = NSButton()
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.isBordered = false
        dot.title = ""
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 5
        dot.tag = row
        dot.target = self
        dot.action = #selector(personColorDotClicked(_:))

        let dotColor: NSColor
        if isHost {
            dotColor = BrandColors.accent
        } else if let hex = entry.color {
            dotColor = NSColor.fromHex(hex) ?? .tertiaryLabelColor
        } else {
            dotColor = .tertiaryLabelColor
        }
        dot.layer?.backgroundColor = dotColor.cgColor
        container.addSubview(dot)

        let nameLabel = NSTextField()
        nameLabel.isBordered = false
        nameLabel.drawsBackground = false
        nameLabel.font = .systemFont(ofSize: 13, weight: isHost ? .semibold : .regular)
        nameLabel.textColor = .labelColor
        nameLabel.isEditable = true
        nameLabel.target = self
        nameLabel.action = #selector(personNameEdited(_:))
        nameLabel.tag = row
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        if isHost {
            nameLabel.stringValue = app?.config.hostName ?? "You"
        } else {
            nameLabel.stringValue = entry.label ?? "(unnamed)"
            if entry.label == nil {
                nameLabel.textColor = .tertiaryLabelColor
            }
        }
        container.addSubview(nameLabel)

        let countLabel = NSTextField(labelWithString: "\(entry.recordingCount)")
        countLabel.font = .systemFont(ofSize: 11)
        countLabel.textColor = .secondaryLabelColor
        countLabel.alignment = .right
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(countLabel)

        var nameTrailingAnchor = countLabel.leadingAnchor
        var nameTrailingConstant: CGFloat = -8

        if isHost {
            let badge = NSTextField(labelWithString: " You ")
            badge.font = .systemFont(ofSize: 9, weight: .bold)
            badge.textColor = BrandColors.accent
            badge.wantsLayer = true
            badge.layer?.cornerRadius = 3
            badge.layer?.backgroundColor = BrandColors.accent.withAlphaComponent(0.15).cgColor
            badge.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(badge)

            NSLayoutConstraint.activate([
                badge.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                badge.trailingAnchor.constraint(equalTo: countLabel.leadingAnchor, constant: -8),
                badge.heightAnchor.constraint(equalToConstant: 16)
            ])
            nameTrailingAnchor = badge.leadingAnchor
            nameTrailingConstant = -6
        }

        NSLayoutConstraint.activate([
            checkbox.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            checkbox.centerYAnchor.constraint(equalTo: container.centerYAnchor),

            dot.widthAnchor.constraint(equalToConstant: 10),
            dot.heightAnchor.constraint(equalToConstant: 10),
            dot.leadingAnchor.constraint(equalTo: checkbox.trailingAnchor, constant: 6),
            dot.centerYAnchor.constraint(equalTo: container.centerYAnchor),

            nameLabel.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 8),
            nameLabel.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: nameTrailingAnchor, constant: nameTrailingConstant),

            countLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            countLabel.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            countLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 24)
        ])

        return container
    }

    private func makeUnnamedHeaderCell(count: Int) -> NSView {
        let container = NSView()
        container.identifier = Self.unnamedHeaderCellID

        let chevron = NSTextField(labelWithString: unnamedExpanded ? "▾" : "▸")
        chevron.font = .systemFont(ofSize: 10)
        chevron.textColor = .secondaryLabelColor
        chevron.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(chevron)

        let label = NSTextField(labelWithString: "\(count) unnamed speaker\(count == 1 ? "" : "s")")
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)

        NSLayoutConstraint.activate([
            chevron.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            chevron.centerYAnchor.constraint(equalTo: container.centerYAnchor),

            label.leadingAnchor.constraint(equalTo: chevron.trailingAnchor, constant: 4),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])

        let click = NSClickGestureRecognizer(target: self, action: #selector(toggleUnnamedExpanded))
        container.addGestureRecognizer(click)

        return container
    }

    @objc func personCheckboxToggled(_ sender: NSButton) {
        let row = sender.tag
        guard row < personRows.count else { return }

        let entryId: UUID
        switch personRows[row] {
        case .host(let e): entryId = e.id
        case .named(let e), .unnamed(let e): entryId = e.id
        case .unnamedHeader: return
        }

        togglePersonFilter(id: entryId)
    }

    @objc func personNameEdited(_ sender: NSTextField) {
        let row = sender.tag
        guard row < personRows.count else { return }

        let entry: SpeakerEntry
        switch personRows[row] {
        case .host(let e): entry = e
        case .named(let e), .unnamed(let e): entry = e
        case .unnamedHeader: return
        }

        let newName = sender.stringValue.trimmingCharacters(in: .whitespaces)

        if entry.isHost {
            app?.setHostName(newName.isEmpty ? nil : newName)
            RecordingContentCache.invalidate()
            loadContentForSelectedTab()
            refreshSpeakerBar()
        } else if newName.isEmpty {
            reloadPersons()
        } else {
            app?.pipeline?.speakerRegistry?.setLabel(id: entry.id, label: newName)
        }
    }

    // MARK: - Color Picker

    @objc func personColorDotClicked(_ sender: NSButton) {
        let row = sender.tag
        guard row < personRows.count else { return }

        let entry: SpeakerEntry
        switch personRows[row] {
        case .host(let e): entry = e
        case .named(let e), .unnamed(let e): entry = e
        case .unnamedHeader: return
        }

        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentSize = NSSize(width: 180, height: 80)

        let viewController = NSViewController()
        let contentView = NSView(frame: NSRect(x: 0, y: 0, width: 180, height: 80))

        let palette = BrandColors.speakerPalette
        let swatchSize: CGFloat = 24
        let spacing: CGFloat = 8
        let startX: CGFloat = 14
        let startY: CGFloat = 40

        for (i, hex) in palette.enumerated() {
            let col = i % 5
            let rowIdx = i / 5
            let x = startX + CGFloat(col) * (swatchSize + spacing)
            let y = startY - CGFloat(rowIdx) * (swatchSize + spacing)

            let swatch = NSButton(frame: NSRect(x: x, y: y, width: swatchSize, height: swatchSize))
            swatch.isBordered = false
            swatch.title = ""
            swatch.wantsLayer = true
            swatch.layer?.cornerRadius = swatchSize / 2
            swatch.layer?.backgroundColor = (NSColor.fromHex(hex) ?? .gray).cgColor

            if entry.color == hex {
                swatch.layer?.borderWidth = 2
                swatch.layer?.borderColor = NSColor.labelColor.cgColor
            }

            swatch.tag = i
            swatch.target = self
            swatch.action = #selector(colorSwatchSelected(_:))
            contentView.addSubview(swatch)
        }

        colorPickerEntryId = entry.id
        colorPickerPopover = popover

        viewController.view = contentView
        popover.contentViewController = viewController
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxX)
    }

    @objc func colorSwatchSelected(_ sender: NSButton) {
        guard let entryId = colorPickerEntryId else { return }
        let palette = BrandColors.speakerPalette
        let index = sender.tag
        guard index >= 0, index < palette.count else { return }

        app?.pipeline?.speakerRegistry?.setColor(id: entryId, color: palette[index])
        colorPickerPopover?.close()
        colorPickerPopover = nil
        colorPickerEntryId = nil
    }
}
