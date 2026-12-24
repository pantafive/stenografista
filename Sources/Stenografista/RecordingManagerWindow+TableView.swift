import AppKit

// MARK: - NSTableViewDataSource

extension RecordingManagerWindow: NSTableViewDataSource {
    // MARK: Drop to import

    public func tableView(
        _ tableView: NSTableView, validateDrop info: NSDraggingInfo,
        proposedRow _: Int, proposedDropOperation _: NSTableView.DropOperation
    ) -> NSDragOperation {
        guard currentTab == .imported,
              !isImportingMedia,
              !MediaImportPanel.importableURLs(MediaImportPanel.fileURLs(from: info.draggingPasteboard)).isEmpty else { return [] }
        tableView.setDropRow(-1, dropOperation: .on)
        return .copy
    }

    public func tableView(
        _: NSTableView, acceptDrop info: NSDraggingInfo,
        row _: Int, dropOperation _: NSTableView.DropOperation
    ) -> Bool {
        let urls = MediaImportPanel.importableURLs(MediaImportPanel.fileURLs(from: info.draggingPasteboard))
        guard currentTab == .imported, !urls.isEmpty, !isImportingMedia else { return false }
        importMedia(urls)
        return true
    }

    public func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === personsTableView { return personRows.count }
        return cachedRows.count
    }

    func rebuildSections() {
        var sections: [(header: String, items: [RecordingItem])] = []
        var currentHeader: String?
        var currentItems: [RecordingItem] = []

        var titles: [Date: String] = [:]
        for item in filteredItems {
            let header: String
            switch item.group {
            case .date(let day):
                header = titles[day] ?? RecordingGroup.date(day).title
                titles[day] = header
            case let group:
                header = group.title
            }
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
        var rows: [RowContent] = []
        var itemIndex = 0
        for section in sections {
            rows.append(.header(section.header))
            for item in section.items {
                rows.append(.item(item, itemIndex: itemIndex))
                itemIndex += 1
            }
        }
        if let name = importingFileName, currentTab == .imported {
            let today = RecordingGroup.today.title
            if sections.first?.header == today {
                rows.insert(.pending(name), at: 1)
            } else {
                rows.insert(contentsOf: [.header(today), .pending(name)], at: 0)
            }
        }
        cachedRows = rows
    }

    enum RowContent {
        case header(String)
        case item(RecordingItem, itemIndex: Int)
        case pending(String)
    }

    func rowContent(at row: Int) -> RowContent? {
        cachedRows.indices.contains(row) ? cachedRows[row] : nil
    }

    func item(atRow row: Int) -> RecordingItem? {
        guard case .item(let item, _) = rowContent(at: row) else { return nil }
        return item
    }

    func tableRowForMergedPath(_ mergedPath: String) -> Int? {
        cachedRows.firstIndex {
            if case .item(let item, _) = $0 { return item.mergedPath == mergedPath }
            return false
        }
    }
}

// MARK: - NSTableViewDelegate

extension RecordingManagerWindow: NSTableViewDelegate {
    static let headerCellID = NSUserInterfaceItemIdentifier("RecordingHeaderCell")
    static let itemCellID = NSUserInterfaceItemIdentifier("RecordingItemCell")

    public func tableView(_ tableView: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        if tableView === personsTableView {
            return personCell(row: row)
        }
        guard let content = rowContent(at: row) else { return nil }

        switch content {
        case .header(let title):
            if let reused = tableView.makeView(withIdentifier: Self.headerCellID, owner: self),
               let label = reused.subviews.first as? NSTextField {
                label.stringValue = title
                return reused
            }
            let cell = NSTextField(labelWithString: title)
            cell.font = Typography.sectionHeader
            cell.textColor = .tertiaryLabelColor
            let container = NSView()
            container.identifier = Self.headerCellID
            cell.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(cell)
            NSLayoutConstraint.activate([
                cell.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: Spacing.large),
                cell.bottomAnchor.constraint(equalTo: container.bottomAnchor)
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

        case .pending(let name):
            let cell = RecordingCellView()
            cell.configureImporting(name)
            return cell
        }
    }

    func pipelineState(for item: RecordingItem) -> RecordingCellView.PipelineState {
        pipelineState(for: item, status: app?.pipeline?.cachedStatus)
    }

    private func pipelineState(
        for item: RecordingItem, status: PostRecordingPipeline.Status?
    ) -> RecordingCellView.PipelineState {
        if let stage = item.captureStage { return stage == .recording ? .recording : .merging }
        let path = item.mergedPath
        if let status, status.currentMergedPath == path, status.isBusy {
            return status.isMerging ? .merging : status.isTranscribing ? .transcribing : .summarizing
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
        let summariesOff = app?.config.summaryEnabled == false || !item.autoSummary
        if item.hasTranscript, item.hasSummary || (summariesOff && item.processingTerminal != .noSpeech) {
            return .done
        }
        if let status, status.memoryDeferredPaths.contains(path) {
            return .waitingForMemory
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

    func pendingMessage(for item: RecordingItem, tab: Int, status: PostRecordingPipeline.Status?) -> String? {
        let outputPath = tab == 1 ? item.transcriptPath : item.summaryPath
        guard !FileManager.default.fileExists(atPath: outputPath) else { return nil }
        let state = pipelineState(for: item, status: status)
        if state == .queuedTranscription, app?.config.transcriptionEnabled == false { return nil }
        let reason: RecordingTabRenderer.QueueReason
        if app?.isCallActive == true {
            reason = .call
        } else if status?.isBusy == true {
            reason = .otherWork
        } else {
            reason = .none
        }
        let progress = state == .transcribing || state == .summarizing ? status?.progressStatus : nil
        return RecordingTabRenderer.pendingMessage(
            for: state, progress: progress, queueReason: reason, hasTranscript: item.hasTranscript)
    }

    public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if tableView === personsTableView {
            return personRowHeight(row)
        }
        guard let content = rowContent(at: row) else { return Metrics.rowItem }
        switch content {
        case .header: return Metrics.rowHeader
        case .item(let item, _): return RecordingCellView.height(for: pipelineState(for: item))
        case .pending: return RecordingCellView.height(for: .transcribing)
        }
    }

    public func tableView(_: NSTableView, rowViewForRow _: Int) -> NSTableRowView? {
        ListRowView()
    }

    public func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if tableView === personsTableView { return false }
        guard let content = rowContent(at: row) else { return false }
        if case .header = content { return true }
        return false
    }

    public func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if tableView === personsTableView {
            return personEntry(at: row) != nil
        }
        guard let content = rowContent(at: row) else { return false }
        if case .item = content { return true }
        return false
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isReloadingMediaList else { return }
        if (notification.object as? NSTableView) === personsTableView {
            showSelectedPerson()
            return
        }
        let row = tableView.selectedRow
        guard row >= 0, let content = rowContent(at: row) else {
            updateSelection(itemIndex: -1)
            return
        }
        guard case .item(let item, let itemIndex) = content else { return }
        updateSelection(itemIndex: itemIndex)
    }
}
