import AppKit

extension RecordingManagerWindow {
    static func lockAction(for item: RecordingItem?) -> (title: String, action: Selector) {
        item?.isLocked == true ? ("Unlock Recording", #selector(unlockRecording)) : ("Lock Recording", #selector(lockRecording))
    }

    func updateLockButton() {
        let (title, action) = Self.lockAction(for: selectedItem)
        let isLocked = selectedItem?.isLocked == true
        headerLockButton.image = NSImage(systemSymbolName: isLocked ? "lock.fill" : "lock.open", accessibilityDescription: title)
        headerLockButton.contentTintColor = isLocked ? Palette.accent : .secondaryLabelColor
        headerLockButton.action = action
        headerLockButton.toolTip = isLocked ? title : title + ": keeps it from being deleted"
        headerLockButton.isEnabled = selectedItem.map(canDelete) ?? false
    }

    @objc func lockRecording(_ sender: Any?) {
        if let item = itemToLock(sender) { setLocked(true, item) }
    }

    @objc func unlockRecording(_ sender: Any?) {
        guard let item = itemToLock(sender), let window, window.attachedSheet == nil else { return }
        Self.unlockAlert(for: item, deletesAutomatically: cachedConfig.autoCleanAudioDays != 0)
            .beginSheetModal(for: window) { [weak self] answer in
                if answer == .alertFirstButtonReturn { self?.setLocked(false, item) }
            }
    }

    private func itemToLock(_ sender: Any?) -> RecordingItem? {
        (sender is NSMenuItem ? contextMenuItem() : selectedItem).flatMap { canDelete($0) ? $0 : nil }
    }

    func setLocked(_ locked: Bool, _ item: RecordingItem) {
        do {
            try RecordingFiles.setLocked(locked, item.mergedPath)
            showLock(locked, item.mergedPath)
        } catch is CancellationError {
            return
        } catch {
            let alert = NSAlert.branded()
            alert.messageText = "Couldn\u{2019}t \(locked ? "lock" : "unlock") \u{201C}\(RecordingCellView.title(for: item))\u{201D}"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
        refreshList()
    }

    private func showLock(_ locked: Bool, _ mergedPath: String) {
        for index in allItems.indices where allItems[index].mergedPath == mergedPath { allItems[index].isLocked = locked }
        if let row = tableRowForMergedPath(mergedPath), case .item(_, let index) = cachedRows[row] {
            filteredItems[index].isLocked = locked
            cachedRows[row] = .item(filteredItems[index], itemIndex: index)
            tableView.reloadData(forRowIndexes: [row], columnIndexes: [0])
        }
        guard selectedItem?.mergedPath == mergedPath else { return }
        selectedItem?.isLocked = locked
        updateLockButton()
        updateInfoPane()
    }

    func refusesToDelete(_ item: RecordingItem) -> Bool {
        guard RecordingFiles.isLocked(item.mergedPath) else { return false }
        if Self.lockedAlert(for: item).runModal() == .alertSecondButtonReturn { setLocked(false, item) }
        return true
    }

    static func unlockAlert(for item: RecordingItem, deletesAutomatically: Bool) -> NSAlert {
        let alert = NSAlert.branded()
        alert.messageText = "Unlock Recording?"
        alert.informativeText = "\u{201C}\(RecordingCellView.title(for: item))\u{201D} can then be deleted"
            + (deletesAutomatically && item.hasAudio ? " by hand, and its audio automatically." : ".")
        alert.addButton(withTitle: "Unlock").keyEquivalent = ""
        alert.addButton(withTitle: "Cancel")
        return alert
    }

    static func lockedAlert(for item: RecordingItem) -> NSAlert {
        let alert = NSAlert.branded()
        alert.messageText = "\u{201C}\(RecordingCellView.title(for: item))\u{201D} is locked"
        alert.informativeText = "To delete the recording or its audio, unlock it first."
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Unlock")
        alert.window.initialFirstResponder = alert.buttons.first
        return alert
    }
}

extension NSImageView {
    static func lockIcon() -> NSImageView {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Locked")
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        icon.contentTintColor = Palette.accent
        icon.isHidden = true
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)
        return icon
    }
}
