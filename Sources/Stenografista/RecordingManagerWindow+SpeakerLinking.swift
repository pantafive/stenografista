import AppKit

struct SpeakerLinkUndo {
    struct Previous {
        let registryId: UUID?
        let noAuto: Bool
    }

    let mergedPath: String
    let previous: [String: Previous]
    let personId: UUID
    let personName: String
    let result: CallVoiceEnrollment.LinkResult

    static func assign(_ labels: [String], to personId: UUID, mergedPath: String) -> [String: Previous] {
        var previous: [String: Previous] = [:]
        RecordingMetadataStore.mutateSpeakers(at: PathUtils.metaPath(for: mergedPath)) { speakers in
            for label in labels {
                var meta = speakers[label] ?? RecordingMetadata.SpeakerMeta()
                previous[label] = Previous(registryId: meta.registryId, noAuto: meta.noAuto)
                meta.registryId = personId
                meta.noAuto = false
                speakers[label] = meta
            }
        }
        return previous
    }

    var message: String {
        if result.otherRecordings > 0 {
            let recordings = result.otherRecordings == 1 ? "1 other recording" : "\(result.otherRecordings) other recordings"
            return "\(personName) is now in \(recordings)."
        }
        if let name = result.addedNames.first {
            return "Later calls with \u{201C}\(name)\u{201D} will show \(personName)."
        }
        return "Linked to \(personName)."
    }
}

final class SpeakerSuggestionButton: NSButton {
    var speakerLabel = ""
    var personId: UUID?
}

final class ExtensionHintButton: NSButton {
    var browserBundleID = ""
}

extension RecordingManagerWindow {
    // MARK: - Choose Person

    func presentPersonChooser(label: String, preselect: UUID? = nil) {
        guard let path = speakerSidebarPath, let anchor = speakerRowViews[label],
              let registry = app?.pipeline?.speakerRegistry,
              let pill = speakerSidebarModel?.groups.flatMap(\.pills).first(where: { $0.transcriptLabels.contains(label) })
        else { return }
        personChooserPopover?.close()
        let shownName = pill.callName ?? DetailText.voiceLabel(label)
        let footnote: String? = pill.callName.map { name in
            CallVoiceEnrollment.isGeneric(name, in: registry)
                ? "Only this recording changes."
                : "Calls where the name is \u{201C}\(name)\u{201D} will show this person, earlier calls too."
        }
        let candidates = registry.allSpeakers()
            .filter { !$0.isHost && $0.label != nil }
            .sorted { ($0.label ?? "").localizedStandardCompare($1.label ?? "") == .orderedAscending }
            .map { entry -> PersonChooserController.Candidate in
                let count = personIndex?.count(of: entry.id) ?? 0
                return .init(id: entry.id, name: entry.label ?? "", color: personColor(entry),
                             detail: count == 1 ? "1 recording" : count > 1 ? "\(count) recordings" : "")
            }
        let controller = PersonChooserController(
            heading: "Who is \u{201C}\(shownName)\u{201D}?", footnote: footnote,
            newPersonTitle: pill.callName.map { "New Person \u{201C}\($0)\u{201D}\u{2026}" } ?? "New Person\u{2026}",
            candidates: candidates, suggested: preselect ?? pill.suggestedPerson?.id
        )
        let embedding = pill.labelsMayMixVoices ? nil : pill.embedding
        controller.onLink = { [weak self] personId in
            self?.personChooserPopover?.close()
            self?.performSpeakerAssignment(labels: [label], speakerId: personId, mergedPath: path, embedding: embedding)
        }
        controller.onNewPerson = { [weak self] in
            self?.personChooserPopover?.close()
            self?.createPerson(labels: [label], mergedPath: path, embedding: embedding, suggestedName: pill.callName)
        }
        controller.onNext = { [weak self] in
            guard let self else { return }
            self.personChooserPopover?.close()
            let others = self.speakerOtherLabels
            guard let index = others.firstIndex(of: label), others.count > 1 else { return }
            self.presentPersonChooser(label: others[(index + 1) % others.count])
        }
        controller.onClose = { [weak self] in self?.personChooserPopover?.close() }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        personChooserPopover = popover
        anchor.scrollToVisible(anchor.bounds)
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minX)
    }

    @objc func suggestionClicked(_ sender: SpeakerSuggestionButton) {
        presentPersonChooser(label: sender.speakerLabel, preselect: sender.personId)
    }

    @objc func choosePersonFromMenu(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? SpeakerAction else { return }
        presentPersonChooser(label: action.transcriptLabel)
    }

    // MARK: - Undo

    func makeUndoRow(_ undo: SpeakerLinkUndo) -> NSView {
        let text = NSTextField(wrappingLabelWithString: undo.message)
        text.font = .systemFont(ofSize: 12)
        text.textColor = .secondaryLabelColor
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let button = NSButton(title: "Undo", target: self, action: #selector(undoSpeakerLink))
        button.controlSize = .small
        button.bezelStyle = .push
        let row = NSStackView(views: [text, button])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        row.wantsLayer = true
        row.layer?.cornerRadius = 10
        row.layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.12).cgColor
        row.setAccessibilityRole(.group)
        return row
    }

    @objc func undoSpeakerLink() {
        guard let undo = speakerLinkUndo else { return }
        speakerLinkUndo = nil
        let directory = cachedConfig.resolvedOutputDirectory
        let registry = app?.pipeline?.speakerRegistry
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            if let registry {
                for name in undo.result.addedNames {
                    CallVoiceEnrollment.forget(callName: name, of: undo.personId, registry: registry, recordingsDirectory: directory)
                }
            }
            RecordingMetadataStore.mutateSpeakers(at: PathUtils.metaPath(for: undo.mergedPath)) { speakers in
                for (label, before) in undo.previous where speakers[label]?.registryId == undo.personId {
                    speakers[label]?.registryId = before.registryId
                    speakers[label]?.noAuto = before.noAuto
                }
            }
            DispatchQueue.main.async { [weak self] in
                RecordingContentCache.invalidate(for: undo.mergedPath)
                self?.loadContentForSelectedTab()
                self?.refreshSpeakerBar()
                self?.reloadPersons()
            }
        }
    }

    // MARK: - Browser extension

    func makeExtensionHintRow(browserBundleID: String) -> NSView {
        let title = NSTextField(labelWithString: "Names from browser calls")
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Don\u{2019}t Show Again")
            ?? NSImage(), target: self, action: #selector(dismissExtensionHint))
        close.isBordered = false
        close.contentTintColor = .secondaryLabelColor
        close.toolTip = "Don\u{2019}t Show Again"
        let header = NSStackView(views: [title, NSView(), close])
        header.orientation = .horizontal
        let text = NSTextField(wrappingLabelWithString: "This call ran in a browser. With the Stenografista extension for Firefox, "
            + "the next call shows each participant\u{2019}s name here instead of Voice 1.")
        text.font = .systemFont(ofSize: 12)
        text.textColor = .secondaryLabelColor
        let get = ExtensionHintButton(title: "Get Extension\u{2026}", target: self, action: #selector(getExtensionFromHint(_:)))
        get.browserBundleID = browserBundleID
        get.controlSize = .small
        get.bezelColor = BrandColors.accent
        let card = NSStackView(views: [header, text, get])
        card.orientation = .vertical
        card.alignment = .leading
        card.spacing = 8
        card.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 12, right: 10)
        card.wantsLayer = true
        card.layer?.cornerRadius = 12
        card.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05).cgColor
        card.setAccessibilityRole(.group)
        card.setAccessibilityLabel("Names from browser calls")
        for view in [header, text] {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.widthAnchor.constraint(equalTo: card.widthAnchor, constant: -22).isActive = true
        }
        return card
    }

    @objc func getExtensionFromHint(_ sender: ExtensionHintButton) {
        BrowserExtensionOffer.openPage(inBrowser: sender.browserBundleID)
    }

    @objc func dismissExtensionHint() {
        BrowserExtensionOffer.dismissHint()
        refreshSpeakerBar()
    }

    // MARK: - Someone else

    @objc func callNameIsSomeoneElse(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? SpeakerAction,
              case .reassignCallName(let personId, let callName) = action.type,
              let registry = app?.pipeline?.speakerRegistry else { return }
        let label = action.transcriptLabel
        let personName = registry.speaker(byId: personId)?.label ?? "this person"
        let directory = cachedConfig.resolvedOutputDirectory
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let count = CallVoiceEnrollment.recordingCount(withCallName: callName, linkedTo: personId, in: directory)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let alert = NSAlert.branded()
                alert.messageText = "\u{201C}\(callName)\u{201D} is not \(personName)?"
                alert.informativeText = (count == 1 ? "1 recording" : "\(count) recordings")
                    + " will show \u{201C}\(callName)\u{201D} again, and later calls with this name will not show \(personName)."
                alert.addButton(withTitle: "Choose Someone Else\u{2026}")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                self.speakerLinkUndo = nil
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    CallVoiceEnrollment.forget(callName: callName, of: personId, registry: registry, recordingsDirectory: directory)
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        RecordingContentCache.invalidate(for: action.mergedPath)
                        self.loadContentForSelectedTab()
                        self.reloadPersons()
                        self.refreshSpeakerBar(then: { [weak self] in self?.presentPersonChooser(label: label) })
                    }
                }
            }
        }
    }

    // MARK: - People

    @objc func showPersonInPeople(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? SpeakerAction,
              case .showInPeople(let personId) = action.type else { return }
        select(.people)
        guard let row = personRows.indices.first(where: { personEntry(at: $0)?.id == personId }) else { return }
        personsTableView?.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        personsTableView?.scrollRowToVisible(row)
        showSelectedPerson()
    }

    func createPerson(labels: [String], mergedPath: String, embedding: [Float]?, suggestedName: String?) {
        let alert = NSAlert.branded()
        alert.messageText = "New Person"
        alert.informativeText = "Enter the person's name:"
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 250, height: 24))
        textField.placeholderString = "Name"
        textField.stringValue = suggestedName ?? ""
        alert.accessoryView = textField
        alert.window.initialFirstResponder = textField

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = textField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let registry = self?.app?.pipeline?.speakerRegistry else { return }
            let id = registry.addSpeaker(embedding: embedding ?? [], label: name, isHost: false)
            DispatchQueue.main.async { [weak self] in
                self?.performSpeakerAssignment(labels: labels, speakerId: id, mergedPath: mergedPath, embedding: nil)
            }
        }
    }
}
