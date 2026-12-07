import AppKit

extension RecordingManagerWindow {
    // MARK: - People list

    func buildPeopleList() -> NSScrollView {
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        let table = NSTableView()
        table.style = .plain
        table.backgroundColor = .clear
        table.headerView = nil
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.selectionHighlightStyle = .regular
        table.allowsMultipleSelection = true
        table.gridStyleMask = []
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("person"))
        column.width = 220
        table.addTableColumn(column)
        table.dataSource = self
        table.delegate = self
        table.menu = personActionsMenu()
        scroll.documentView = table
        personsScrollView = scroll
        personsTableView = table
        return scroll
    }

    func reloadPersons() {
        guard let registry = app?.pipeline?.speakerRegistry else { return }
        let all = registry.allSpeakers()
        personEntries = all
        let query = currentTab == .people ? searchField.stringValue : ""
        let hostName = app?.config.hostName ?? "You"
        var rows: [PersonRow] = []
        for entry in all where entry.isHost && PersonList.matches(name: hostName, query: query) {
            rows.append(.host(entry))
        }
        let named = all.filter { !$0.isHost && $0.label != nil && PersonList.matches(name: $0.label, query: query) }
            .sorted { ($0.label ?? "").localizedStandardCompare($1.label ?? "") == .orderedAscending }
        if !named.isEmpty {
            rows.append(.section("Everyone"))
            rows += named.map { .named($0) }
        }
        let unnamed = all.filter { !$0.isHost && $0.label == nil && PersonList.matches(name: nil, query: query) }
            .sorted { $0.lastUpdated > $1.lastUpdated }
        if !unnamed.isEmpty {
            rows.append(.unnamedHeader(count: unnamed.count))
            if unnamedExpanded { rows += unnamed.map { .unnamed($0) } }
        }
        let selected = selectedPersonIDs()
        personRows = rows
        let shown = rows.compactMap { row -> SpeakerEntry? in
            switch row {
            case .host(let entry), .named(let entry), .unnamed(let entry): return entry
            case .section, .unnamedHeader: return nil
            }
        }
        personInitials = Dictionary(uniqueKeysWithValues: zip(shown.map(\.id), PersonStyle.distinctInitials(shown.map(displayName))))
        isReloadingMediaList = true
        personsTableView?.reloadData()
        let indexes = IndexSet(rows.indices.filter { personEntry(at: $0).map { selected.contains($0.id) } ?? false })
        let fallback = rows.indices.first { personEntry(at: $0) != nil }.map { IndexSet(integer: $0) } ?? IndexSet()
        personsTableView?.selectRowIndexes(indexes.isEmpty ? fallback : indexes, byExtendingSelection: false)
        isReloadingMediaList = false
        if currentTab == .people {
            updateFooter()
            showSelectedPerson()
        }
        rebuildPersonIndex(registry: registry, hostID: all.first(where: \.isHost)?.id)
    }

    private func rebuildPersonIndex(registry: SpeakerRegistering, hostID: UUID?) {
        let generation = UUID()
        personIndexGeneration = generation
        let items = allItems
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let index = PersonIndex.build(items: items, hostID: hostID, registry: registry)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.personIndexGeneration == generation else { return }
                self.personIndex = index
                let selected = self.personsTableView?.selectedRowIndexes ?? IndexSet()
                self.isReloadingMediaList = true
                self.personsTableView?.reloadData()
                self.personsTableView?.selectRowIndexes(selected, byExtendingSelection: false)
                self.isReloadingMediaList = false
                if self.currentTab == .people { self.showSelectedPerson() }
            }
        }
    }

    func personEntry(at row: Int) -> SpeakerEntry? {
        guard row >= 0, row < personRows.count else { return nil }
        switch personRows[row] {
        case .host(let entry), .named(let entry), .unnamed(let entry): return entry
        case .section, .unnamedHeader: return nil
        }
    }

    func selectedPersonIDs() -> Set<UUID> {
        guard let table = personsTableView else { return [] }
        return Set(table.selectedRowIndexes.compactMap { personEntry(at: $0)?.id })
    }

    private func selectedPersons() -> [SpeakerEntry] {
        guard let table = personsTableView else { return [] }
        let clicked = table.clickedRow
        if clicked >= 0, !table.selectedRowIndexes.contains(clicked) {
            return personEntry(at: clicked).map { [$0] } ?? []
        }
        return table.selectedRowIndexes.compactMap { personEntry(at: $0) }
    }

    func displayName(_ entry: SpeakerEntry) -> String {
        entry.isHost ? (app?.config.hostName ?? "You") : (entry.label ?? "Unnamed voice")
    }

    func personColor(_ entry: SpeakerEntry) -> NSColor {
        let index = personRows.firstIndex { if case .named(let other) = $0 { return other.id == entry.id }; return false } ?? 0
        return PersonStyle.color(for: entry, index: entry.isHost ? 0 : index)
    }

    func personCell(row: Int) -> NSView? {
        guard row >= 0, row < personRows.count else { return nil }
        switch personRows[row] {
        case .section(let title):
            let cell = PeopleHeaderCellView()
            cell.label.stringValue = title
            return cell
        case .unnamedHeader(let count):
            let cell = PeopleHeaderCellView()
            cell.label.stringValue = (unnamedExpanded ? "\u{25BE} " : "\u{25B8} ") + "Unnamed \u{00B7} \(count)"
            cell.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(toggleUnnamedExpanded)))
            return cell
        case .host(let entry), .named(let entry), .unnamed(let entry):
            let cell = PersonCellView()
            let count = personIndex?.count(of: entry.id)
            let recordings = count.map { $0 == 1 ? "1 recording" : "\($0) recordings" } ?? ""
            let detail = entry.isHost ? (recordings.isEmpty ? "You" : "You \u{00B7} " + recordings) : recordings
            cell.configure(name: displayName(entry), detail: detail,
                           color: personColor(entry), dimmed: entry.label == nil && !entry.isHost,
                           initials: personInitials[entry.id])
            return cell
        }
    }

    func personRowHeight(_ row: Int) -> CGFloat {
        guard row >= 0, row < personRows.count else { return 47 }
        switch personRows[row] {
        case .section, .unnamedHeader: return 30
        default: return 47
        }
    }

    @objc func toggleUnnamedExpanded() {
        unnamedExpanded.toggle()
        reloadPersons()
    }

    // MARK: - Person detail

    func buildPersonsPanel() -> NSView {
        let detail = PersonDetailView()
        detail.translatesAutoresizingMaskIntoConstraints = false
        detail.onRename = { [weak self] in self?.renameSelectedPerson() }
        detail.onMerge = { [weak self] in self?.mergeSelectedPersons() }
        detail.onOpenRecording = { [weak self] path in self?.openRecording(path) }
        detail.onForgetCallName = { [weak self] callName in self?.forgetCallNameOfSelectedPerson(callName) }
        detail.onForgetVoice = { [weak self] in self?.forgetVoiceOfSelectedPerson() }
        personDetailView = detail
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(detail)
        NSLayoutConstraint.activate([
            detail.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
            detail.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            detail.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            detail.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        return container
    }

    func showSelectedPerson() {
        guard let detail = personDetailView else { return }
        let persons = selectedPersons()
        guard let entry = persons.first else {
            detail.isHidden = true
            return
        }
        detail.isHidden = false
        let ids = Set(persons.map(\.id))
        if persons.count > 1 {
            detail.showSelection(subject: ids, names: persons.map(displayName))
        } else {
            detail.show(subject: ids, name: displayName(entry), color: personColor(entry),
                         recordings: personIndex?.count(of: entry.id), samples: entry.fingerprints.count,
                         callNames: entry.callNames)
        }
        guard let index = personIndex else { return }
        let generation = UUID()
        personScanGeneration = generation
        let single = persons.count == 1
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = index.recordings(withAll: ids)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.personScanGeneration == generation else { return }
                detail.setRecordings(found)
                if single {
                    detail.setSubtitle(recordings: found.count, seconds: found.reduce(0) { $0 + $1.seconds })
                }
            }
        }
    }

    // MARK: - Names in calls and voice

    func forgetCallNameOfSelectedPerson(_ callName: String) {
        guard let entry = selectedPersons().first, selectedPersons().count == 1,
              let registry = app?.pipeline?.speakerRegistry else { return }
        let name = displayName(entry)
        let directory = cachedConfig.resolvedOutputDirectory
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let count = CallVoiceEnrollment.recordingCount(withCallName: callName, linkedTo: entry.id, in: directory)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let alert = NSAlert.branded()
                alert.messageText = "Stop using \u{201C}\(callName)\u{201D} for \(name)?"
                alert.informativeText = (count == 1 ? "1 recording" : "\(count) recordings")
                    + " will show \u{201C}\(callName)\u{201D} again, and later calls will too. "
                    + "The voice samples stay; Forget Voice resets them."
                alert.addButton(withTitle: "Stop Using")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                self.changeReversibly { change in
                    CallVoiceEnrollment.forget(callName: callName, of: entry.id, registry: registry, recordingsDirectory: directory)
                    change.actionName = "Stop Using Call Name"
                    change.title = "Stopped using \u{201C}\(callName)\u{201D} for \(name)."
                }
            }
        }
    }

    func forgetVoiceOfSelectedPerson() {
        guard let entry = selectedPersons().first, selectedPersons().count == 1,
              let registry = app?.pipeline?.speakerRegistry else { return }
        let name = displayName(entry)
        let alert = NSAlert.branded()
        alert.messageText = "Forget the voice of \(name)?"
        alert.informativeText = "The app stops naming \(name) by voice until you confirm them in a recording again. "
            + "Names in calls keep working."
        alert.addButton(withTitle: "Forget")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        changeReversibly { change in
            registry.clearFingerprints(id: entry.id)
            change.actionName = "Forget Voice"
            change.title = "Forgot the voice of \(name)."
        }
    }

    // MARK: - Actions

    func personActionsMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        return menu
    }

    func fillPersonActionsMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let persons = selectedPersons()
        guard let entry = persons.first else { return }
        if persons.count > 1 {
            let merge = NSMenuItem(title: "Merge \(persons.count) People\u{2026}", action: #selector(mergeMenuClicked), keyEquivalent: "")
            merge.target = self
            merge.isEnabled = persons.filter { !$0.isHost }.count >= 2
            menu.addItem(merge)
            return
        }
        let rename = NSMenuItem(title: entry.label == nil && !entry.isHost ? "Name\u{2026}" : "Rename\u{2026}",
                                action: #selector(renameMenuClicked), keyEquivalent: "")
        rename.target = self
        menu.addItem(rename)
        let colour = NSMenuItem(title: "Colour", action: nil, keyEquivalent: "")
        let swatches = NSMenu()
        for (index, hex) in BrandColors.speakerPalette.enumerated() {
            let name = BrandColors.speakerPaletteNames[index]
            let item = NSMenuItem(title: name, action: #selector(colourMenuClicked(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.image = Self.swatch(hex)
            item.state = entry.color == hex ? .on : .off
            swatches.addItem(item)
        }
        colour.submenu = swatches
        menu.addItem(colour)
        guard !entry.isHost else { return }
        let merge = NSMenuItem(title: "Merge with\u{2026}", action: #selector(mergeMenuClicked), keyEquivalent: "")
        merge.target = self
        menu.addItem(merge)
        menu.addItem(.separator())
        let delete = NSMenuItem(title: "Delete\u{2026}", action: #selector(deleteMenuClicked), keyEquivalent: "")
        delete.target = self
        menu.addItem(delete)
    }

    private static func swatch(_ hex: String) -> NSImage {
        NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
            (NSColor.fromHex(hex) ?? .gray).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
    }

    @objc private func renameMenuClicked() {
        renameSelectedPerson()
    }

    @objc private func colourMenuClicked(_ sender: NSMenuItem) {
        guard let entry = selectedPersons().first, sender.tag < BrandColors.speakerPalette.count else { return }
        app?.pipeline?.speakerRegistry?.setColor(id: entry.id, color: BrandColors.speakerPalette[sender.tag])
    }

    @objc private func mergeMenuClicked() {
        mergeSelectedPersons()
    }

    @objc private func deleteMenuClicked() {
        guard let entry = selectedPersons().first, !entry.isHost, let window else { return }
        let alert = NSAlert.branded()
        alert.messageText = "Delete \(displayName(entry))?"
        alert.informativeText = "Existing transcripts will not be affected."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        let name = displayName(entry)
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let registry = self?.app?.pipeline?.speakerRegistry else { return }
            self?.changeReversibly { change in
                registry.removeSpeaker(id: entry.id)
                change.actionName = "Delete Person"
                change.title = "Deleted \(name)."
            }
        }
    }

    func renameSelectedPerson() {
        guard let entry = selectedPersons().first, let window else { return }
        let alert = NSAlert.branded()
        alert.messageText = entry.label == nil && !entry.isHost ? "Name This Voice" : "Rename \(displayName(entry))"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = entry.isHost ? (app?.config.hostName ?? "") : (entry.label ?? "")
        field.placeholderString = "Name"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespaces)
            if entry.isHost {
                self.app?.setHostName(name.isEmpty ? nil : name)
                RecordingContentCache.invalidate()
                self.loadContentForSelectedTab()
                self.refreshSpeakerBar()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.reloadPersons() }
            } else if !name.isEmpty, name != entry.label, let registry = self.app?.pipeline?.speakerRegistry {
                let oldName = self.displayName(entry)
                self.changeReversibly { change in
                    registry.setLabel(id: entry.id, label: name)
                    change.actionName = "Rename Person"
                    change.title = "Renamed \(oldName) to \(name)."
                }
            }
        }
    }

    func mergeSelectedPersons() {
        let persons = selectedPersons().filter { !$0.isHost }
        if persons.count >= 2 {
            confirmMerge(persons)
        } else if let source = persons.first {
            mergeOne(source)
        }
    }

    private func confirmMerge(_ persons: [SpeakerEntry]) {
        guard let window else { return }
        let alert = NSAlert.branded()
        alert.messageText = "Merge \(persons.count) people?"
        alert.informativeText = persons.map { "\(displayName($0)) \u{2014} \(Self.recordingsText(indexedCount($0)))" }
            .joined(separator: "\n")
            + "\n\nVoice profiles are combined and every recording is reassigned to the person you keep."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Merge")
        alert.addButton(withTitle: "Cancel")
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 280, height: 26), pullsDown: false)
        for person in PersonList.mergeCandidates(checked: Set(persons.map(\.id)), in: persons) {
            let item = NSMenuItem(title: "Keep \(displayName(person)) (\(Self.recordingsText(indexedCount(person))))",
                                  action: nil, keyEquivalent: "")
            item.representedObject = person.id
            popup.menu?.addItem(item)
        }
        alert.accessoryView = popup
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn,
                  let target = popup.selectedItem?.representedObject as? UUID else { return }
            self?.mergePersons(persons.map(\.id).filter { $0 != target }, into: target)
        }
    }

    private func mergeOne(_ source: SpeakerEntry) {
        guard let registry = app?.pipeline?.speakerRegistry, let window else { return }
        let centroid = source.centroid
        let candidates = registry.allSpeakers().compactMap { other -> (entry: SpeakerEntry, sim: Float)? in
            guard other.id != source.id, !other.isHost, let sim = other.bestSimilarity(to: centroid) else { return nil }
            return (other, sim)
        }
        .sorted { $0.sim > $1.sim }
        let alert = NSAlert.branded()
        guard !candidates.isEmpty else {
            alert.messageText = "No other people"
            alert.informativeText = "There is nobody to merge with."
            alert.beginSheetModal(for: window)
            return
        }
        alert.messageText = "Merge \(displayName(source)) into\u{2026}"
        alert.informativeText = "Voice profiles are combined and all recordings are updated."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Merge")
        alert.addButton(withTitle: "Cancel")
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 280, height: 26), pullsDown: false)
        for candidate in candidates {
            let item = NSMenuItem(title: "\(displayName(candidate.entry)) (\(Int(candidate.sim * 100)) % similar)",
                                  action: nil, keyEquivalent: "")
            item.representedObject = candidate.entry.id
            popup.menu?.addItem(item)
        }
        alert.accessoryView = popup
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn,
                  let target = popup.selectedItem?.representedObject as? UUID else { return }
            self?.mergePersons([source.id], into: target)
        }
    }

    func mergePersons(_ sourceIds: [UUID], into targetId: UUID) {
        guard let registry = app?.pipeline?.speakerRegistry else { return }
        let outputDir = cachedConfig.resolvedOutputDirectory
        let names = sourceIds.compactMap { registry.speaker(byId: $0) }.map(displayName)
        let targetName = registry.speaker(byId: targetId).map(displayName) ?? "this person"
        changeReversibly { change in
            for sourceId in sourceIds {
                registry.mergeSpeakers(from: sourceId, into: targetId)
                SpeakerRegistry.rewriteMetaFiles(replacing: sourceId, with: targetId, in: outputDir)
            }
            change.actionName = "Merge People"
            change.title = names.count == 1
                ? "Merged \(names[0]) into \(targetName)."
                : "Merged \(names.count) people into \(targetName)."
        }
    }

    private func indexedCount(_ person: SpeakerEntry) -> Int {
        personIndex?.count(of: person.id) ?? person.recordingCount
    }

    private static func recordingsText(_ count: Int) -> String {
        count == 1 ? "1 recording" : "\(count) recordings"
    }
}
