import AppKit

final class UndoToken {
    let change: ReversibleChange
    var isReverted = false

    init(_ change: ReversibleChange) {
        self.change = change
    }
}

extension RecordingManagerWindow {
    public func windowWillReturnUndoManager(_: NSWindow) -> UndoManager? {
        changeUndoManager
    }

    func changeReversibly(then completion: (() -> Void)? = nil, _ work: @escaping (inout ReversibleChange) -> Void) {
        let registry = app?.pipeline?.speakerRegistry
        let journal = ChangeJournal(directory: cachedConfig.resolvedOutputDirectory)
        changeQueue.async { [weak self] in
            let change = ReversibleChange.record(registry: registry, work)
            if !change.isEmpty { journal.append(.done, change, source: "app") }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.refreshAfterChange(change)
                if !change.isEmpty { self.offerUndo(change) }
                completion?()
            }
        }
    }

    private func offerUndo(_ change: ReversibleChange) {
        let token = UndoToken(change)
        // The handler captures the token because the undo manager does not retain its target.
        changeUndoManager.registerUndo(withTarget: token) { [weak self] _ in self?.revert(token) }
        changeUndoManager.setActionName(change.actionName)
        undoBanner.show(change.title) { [weak self] in
            self?.changeUndoManager.removeAllActions(withTarget: token)
            self?.revert(token)
        }
    }

    private func revert(_ token: UndoToken) {
        guard !token.isReverted else { return }
        token.isReverted = true
        undoBanner.hide()
        let registry = app?.pipeline?.speakerRegistry
        let journal = ChangeJournal(directory: cachedConfig.resolvedOutputDirectory)
        changeQueue.async { [weak self] in
            let unrestored = token.change.revert(registry: registry)
            journal.append(.undone, token.change, source: "app", unrestored: unrestored)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.refreshAfterChange(token.change)
                self.resummarize(token.change.staleSummaries)
                if !unrestored.isEmpty { self.reportUnrestored(unrestored, journal: journal) }
            }
        }
    }

    private func refreshAfterChange(_ change: ReversibleChange) {
        RecordingContentCache.invalidate()
        if change.trashed.isEmpty {
            loadContentForSelectedTab()
        } else {
            refreshList()
        }
        refreshSpeakerBar()
        reloadPersons()
        if !change.staleSummaries.isEmpty { app?.triggerPipelineScan() }
    }

    private func resummarize(_ mergedPaths: [String]) {
        guard let app else { return }
        for mergedPath in mergedPaths {
            let settings = RecordingMetadataStore.load(from: PathUtils.metaPath(for: mergedPath))?.summary
                ?? RecordingMetadata.SummarySettings(model: app.config.summaryModel, language: nil, customPrompt: nil)
            app.resummarizeRecording(mergedPath: mergedPath, srtPath: PathUtils.transcriptPath(for: mergedPath), settings: settings)
        }
    }

    private func reportUnrestored(_ paths: [String], journal: ChangeJournal) {
        let alert = NSAlert.branded()
        alert.messageText = "Some changes could not be undone"
        alert.informativeText = paths.joined(separator: "\n")
            + "\n\nThey changed again after this action or left the Trash. "
            + "The details are in \(URL(fileURLWithPath: journal.path).lastPathComponent) in the Stenografista data folder."
        alert.alertStyle = .warning
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}
