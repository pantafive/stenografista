import AppKit

// MARK: - NSTextFieldDelegate (title editing)

extension RecordingManagerWindow: NSTextFieldDelegate {
    public func controlTextDidEndEditing(_ obj: Notification) {
        guard obj.object as? NSTextField === headerLabel else { return }
        guard isEditingTitle else { return }
        guard let mergedPath = selectedItem?.mergedPath else { return }
        saveTitleNow(headerLabel.stringValue, for: mergedPath)
        exitTitleEditMode()
    }

    @objc func headerLabelClicked(_: NSClickGestureRecognizer) {
        guard selectedItem != nil, !isEditingTitle else { return }
        enterTitleEditMode()
    }

    @objc func applyTitleClicked(_: NSButton) {
        guard let mergedPath = selectedItem?.mergedPath else { return }
        saveTitleNow(headerLabel.stringValue, for: mergedPath)
        exitTitleEditMode()
    }

    @objc func resetTitleClicked(_: NSButton) {
        headerLabel.stringValue = preTitleEditValue
        exitTitleEditMode()
    }

    @objc func regenerateTitleClicked(_: NSButton) {
        guard let mergedPath = selectedItem?.mergedPath else { return }
        let metaPath = PathUtils.metaPath(for: mergedPath)

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let title = RecordingMetadataStore.regenerateTitle(at: metaPath) else { return }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.headerLabel.stringValue = title
                for i in self.allItems.indices where self.allItems[i].mergedPath == mergedPath {
                    self.allItems[i].title = title
                }
                for i in self.filteredItems.indices where self.filteredItems[i].mergedPath == mergedPath {
                    self.filteredItems[i].title = title
                }
                if self.selectedItem?.mergedPath == mergedPath {
                    self.selectedItem?.title = title
                    if let item = self.selectedItem { self.updateDetailHeader(item) }
                }
                self.rebuildSections()
                if let row = self.tableRowForMergedPath(mergedPath) {
                    self.tableView.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
                }
                self.updateRegenerateButtonVisibility()
            }
        }
    }

    func enterTitleEditMode() {
        isEditingTitle = true
        preTitleEditValue = headerLabel.stringValue
        if let item = selectedItem, item.title == nil, item.importedFilename == nil { headerLabel.stringValue = "" }
        headerClickGesture.isEnabled = false
        headerLabel.isEditable = true
        headerLabel.isBordered = true
        headerLabel.isBezeled = true
        headerLabel.drawsBackground = true
        headerLabel.becomeFirstResponder()
        headerLabel.currentEditor()?.selectAll(nil)
        titleApplyButton.isHidden = false
        titleResetButton.isHidden = false
        titleRegenerateButton.isHidden = true
        processSkipButton.isHidden = true
        headerRoundButtons.forEach { $0.isHidden = true }
        titleButtonsAtEdge.isActive = true
    }

    func exitTitleEditMode() {
        isEditingTitle = false
        titleButtonsAtEdge.isActive = false
        headerRoundButtons.forEach { $0.isHidden = false }
        headerClickGesture.isEnabled = true
        headerLabel.isEditable = false
        headerLabel.isBordered = false
        headerLabel.isBezeled = false
        headerLabel.drawsBackground = false
        titleApplyButton.isHidden = true
        titleResetButton.isHidden = true
        window?.makeFirstResponder(nil)
        updateRegenerateButtonVisibility()
        updateProcessButton()
    }

    func updateRegenerateButtonVisibility() {
        guard !isEditingTitle, let mergedPath = selectedItem?.mergedPath else {
            titleRegenerateButton.isHidden = true
            return
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let metaPath = PathUtils.metaPath(for: mergedPath)
            var meta = RecordingMetadataStore.load(from: metaPath)

            if var m = meta, m.importInfo?.originalTitle == nil, m.generatedTitle == nil, !m.titleEditedByUser, m.title != nil {
                m.generatedTitle = m.title
                try? RecordingMetadataStore.save(m, to: metaPath)
                meta = m
            }

            let generated = meta?.importInfo?.originalTitle ?? meta?.generatedTitle
            let show = meta?.titleEditedByUser == true && generated != nil
                && meta?.title != generated
            DispatchQueue.main.async { [weak self] in
                guard let self, self.selectedItem?.mergedPath == mergedPath, !self.isEditingTitle else { return }
                self.titleRegenerateButton.isHidden = !show
            }
        }
    }

    func saveTitleNow(_ newTitle: String, for mergedPath: String) {
        let metaPath = PathUtils.metaPath(for: mergedPath)
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let editedTitle: String? = trimmed.isEmpty ? nil : trimmed

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let title = RecordingMetadataStore.saveUserTitle(editedTitle, to: metaPath).title

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                for i in self.allItems.indices where self.allItems[i].mergedPath == mergedPath {
                    self.allItems[i].title = title
                }
                for i in self.filteredItems.indices where self.filteredItems[i].mergedPath == mergedPath {
                    self.filteredItems[i].title = title
                }
                if self.selectedItem?.mergedPath == mergedPath {
                    self.selectedItem?.title = title
                    if let item = self.selectedItem { self.updateDetailHeader(item) }
                }
                self.rebuildSections()
                if let row = self.tableRowForMergedPath(mergedPath) {
                    self.tableView.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
                }
                self.updateRegenerateButtonVisibility()
                if title == nil { self.refreshList() }
            }
        }
    }
}
