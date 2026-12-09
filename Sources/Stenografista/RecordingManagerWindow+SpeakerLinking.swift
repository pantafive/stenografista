import AppKit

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
            defaultName: pill.callName,
            candidates: candidates, suggested: preselect ?? pill.suggestedPerson?.id
        )
        let embedding = pill.labelsMayMixVoices ? nil : pill.embedding
        controller.onLink = { [weak self] personId in
            self?.personChooserPopover?.close()
            self?.performSpeakerAssignment(labels: [label], speakerId: personId, mergedPath: path, embedding: embedding)
        }
        controller.onNewPerson = { [weak self] name in
            self?.personChooserPopover?.close()
            self?.addPerson(named: name, labels: [label], mergedPath: path, embedding: embedding)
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

    // MARK: - Browser extension

    func makeExtensionHintRow(browserBundleID: String, browser: BrowserExtensionOffer.Browser) -> NSView {
        let title = NSTextField(labelWithString: "Names from browser calls")
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Don\u{2019}t Show Again")
            ?? NSImage(), target: self, action: #selector(dismissExtensionHint))
        close.isBordered = false
        close.contentTintColor = .secondaryLabelColor
        close.toolTip = "Don\u{2019}t Show Again"
        let header = NSStackView(views: [title, NSView(), close])
        header.orientation = .horizontal
        let text = NSTextField(wrappingLabelWithString: "This call ran in a browser. With the Stenografista extension for \(browser.name), "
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
                self.changeReversibly(then: { [weak self] in
                    self?.refreshSpeakerBar(then: { [weak self] in self?.presentPersonChooser(label: label) })
                }, { change in
                    CallVoiceEnrollment.forget(callName: callName, of: personId, registry: registry, recordingsDirectory: directory)
                    change.actionName = "Unlink Call Name"
                    change.title = "\u{201C}\(callName)\u{201D} is no longer \(personName)."
                })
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

    func addPerson(named name: String, labels: [String], mergedPath: String, embedding: [Float]?) {
        guard let registry = app?.pipeline?.speakerRegistry else { return }
        let directory = cachedConfig.resolvedOutputDirectory
        changeReversibly { change in
            let id = registry.addSpeaker(embedding: embedding ?? [], label: name, isHost: false)
            let result = Self.link(labels, to: id, mergedPath: mergedPath, embedding: nil, registry: registry, directory: directory)
            change.actionName = "New Person"
            change.title = ["Created \(name).", Self.linkDetail(personName: name, result)].compactMap { $0 }.joined(separator: " ")
        }
    }

    func performSpeakerAssignment(labels: [String], speakerId: UUID, mergedPath: String, embedding: [Float]?) {
        guard let registry = app?.pipeline?.speakerRegistry else { return }
        let directory = cachedConfig.resolvedOutputDirectory
        changeReversibly { change in
            let result = Self.link(labels, to: speakerId, mergedPath: mergedPath, embedding: embedding, registry: registry,
                                   directory: directory)
            let name = registry.speaker(byId: speakerId)?.label ?? "this person"
            change.actionName = "Link Voice"
            change.title = ["Linked to \(name).", Self.linkDetail(personName: name, result)].compactMap { $0 }.joined(separator: " ")
        }
    }

    private static func link(
        _ labels: [String], to personId: UUID, mergedPath: String, embedding: [Float]?, registry: SpeakerRegistering, directory: String
    ) -> CallVoiceEnrollment.LinkResult {
        RecordingMetadataStore.mutateSpeakers(at: PathUtils.metaPath(for: mergedPath)) { speakers in
            for label in labels {
                var meta = speakers[label] ?? RecordingMetadata.SpeakerMeta()
                meta.registryId = personId
                meta.noAuto = false
                speakers[label] = meta
            }
        }
        if let embedding, !embedding.isEmpty {
            registry.addFingerprint(id: personId, embedding: embedding)
        }
        return CallVoiceEnrollment.linkAssignedLabels(
            labels, mergedPath: mergedPath, personId: personId, registry: registry, recordingsDirectory: directory
        )
    }

    private static func linkDetail(personName: String, _ result: CallVoiceEnrollment.LinkResult) -> String? {
        if result.otherRecordings > 0 {
            let recordings = result.otherRecordings == 1 ? "1 other recording" : "\(result.otherRecordings) other recordings"
            return "\(personName) is now in \(recordings) too."
        }
        return result.addedNames.first.map { "Later calls with \u{201C}\($0)\u{201D} will show \(personName)." }
    }
}
