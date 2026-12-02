import AppKit

// MARK: - Persons tab: name filter and merging checked persons

extension RecordingManagerWindow {

    func buildPersonsBar() -> NSView {
        let bar = NSView()
        bar.translatesAutoresizingMaskIntoConstraints = false

        let field = NSSearchField()
        field.placeholderString = "Filter persons\u{2026}"
        field.translatesAutoresizingMaskIntoConstraints = false
        field.target = self
        field.action = #selector(personFilterChanged(_:))
        bar.addSubview(field)

        let merge = NSButton(title: "Merge\u{2026}", target: self, action: #selector(mergeCheckedPersonsClicked(_:)))
        merge.bezelStyle = .rounded
        merge.toolTip = "Merge the checked persons into one"
        merge.translatesAutoresizingMaskIntoConstraints = false
        merge.isEnabled = false
        bar.addSubview(merge)

        personFilterField = field
        personMergeButton = merge

        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: bar.topAnchor, constant: Spacing.medium),
            field.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -Spacing.small),
            field.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: Spacing.medium),
            merge.leadingAnchor.constraint(equalTo: field.trailingAnchor, constant: Spacing.small),
            merge.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -Spacing.large),
            merge.centerYAnchor.constraint(equalTo: field.centerYAnchor)
        ])
        return bar
    }

    @objc func personFilterChanged(_: NSSearchField) {
        reloadPersons()
    }

    func updatePersonMergeButton() {
        let count = PersonList.mergeCandidates(checked: filteredPersonIds, in: personEntries).count
        personMergeButton?.isEnabled = count >= 2
        personMergeButton?.title = count >= 2 ? "Merge \(count)\u{2026}" : "Merge\u{2026}"
    }

    @objc func mergeCheckedPersonsClicked(_: NSButton) {
        guard let registry = app?.pipeline?.speakerRegistry else { return }
        let persons = PersonList.mergeCandidates(checked: filteredPersonIds, in: registry.allSpeakers())
        guard persons.count >= 2 else { return }

        let alert = NSAlert()
        alert.messageText = "Merge \(persons.count) persons?"
        let names = persons.map { "\($0.label ?? "Unnamed") — \(recordingsText($0.recordingCount))" }
        alert.informativeText = names.joined(separator: "\n")
            + "\n\nVoice profiles are combined and every recording is reassigned to the person you keep. "
            + "This cannot be undone."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Merge")
        alert.addButton(withTitle: "Cancel")

        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 280, height: 26), pullsDown: false)
        for person in persons {
            let title = "Keep \(person.label ?? "Unnamed") (\(recordingsText(person.recordingCount)))"
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = person.id
            popup.menu?.addItem(item)
        }
        alert.accessoryView = popup

        guard alert.runModal() == .alertFirstButtonReturn,
              let targetId = popup.selectedItem?.representedObject as? UUID else { return }
        let sourceIds = persons.map(\.id).filter { $0 != targetId }
        filteredPersonIds.subtract(sourceIds)
        personsTableView?.reloadData()
        updatePersonMergeButton()
        mergePersons(sourceIds, into: targetId)
    }

    private func recordingsText(_ count: Int) -> String {
        "\(count) recording\(count == 1 ? "" : "s")"
    }
}
