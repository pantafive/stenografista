import AppKit

final class PersonChooserController: NSViewController {
    struct Candidate {
        let id: UUID
        let name: String
        let color: NSColor
        let detail: String
    }

    var onLink: ((UUID) -> Void)?
    var onNewPerson: (() -> Void)?
    var onNext: (() -> Void)?
    var onClose: (() -> Void)?

    private let heading: String
    private let footnote: String?
    private let newPersonTitle: String
    private let candidates: [Candidate]
    private var shown: [Candidate] = []
    private let search = NSSearchField()
    private let table = NSTableView()
    private let linkButton = NSButton(title: "Link", target: nil, action: nil)

    init(heading: String, footnote: String?, newPersonTitle: String, candidates: [Candidate], suggested: UUID?) {
        self.heading = heading
        self.footnote = footnote
        self.newPersonTitle = newPersonTitle
        if let suggested, let first = candidates.first(where: { $0.id == suggested }) {
            self.candidates = [first] + candidates.filter { $0.id != suggested }
        } else {
            self.candidates = candidates
        }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("PersonChooserController is built in code only")
    }

    override func loadView() {
        let title = NSTextField(labelWithString: heading)
        title.font = .systemFont(ofSize: 14, weight: .bold)
        title.lineBreakMode = .byTruncatingTail
        search.placeholderString = "Search people"
        search.delegate = self
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(searchChanged)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("person"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 30
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.style = .plain
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(linkSelected)
        table.setAccessibilityLabel("People")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: 32 * 6).isActive = true

        let newPerson = NSButton(title: newPersonTitle, target: self, action: #selector(newPersonClicked))
        newPerson.isBordered = false
        newPerson.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        newPerson.imagePosition = .imageLeading
        newPerson.contentTintColor = .labelColor
        newPerson.font = .systemFont(ofSize: 13)

        var views: [NSView] = [title, search, scroll, Self.separator(), newPerson]
        if let footnote {
            let note = NSTextField(wrappingLabelWithString: footnote)
            note.font = .systemFont(ofSize: 11)
            note.textColor = .secondaryLabelColor
            views.append(note)
        }
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelClicked))
        cancel.keyEquivalent = "\u{1b}"
        linkButton.target = self
        linkButton.action = #selector(linkSelected)
        linkButton.keyEquivalent = "\r"
        let buttons = NSStackView(views: [NSView(), cancel, linkButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        views.append(buttons)

        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        for view in views where view !== title && view !== newPerson {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.widthAnchor.constraint(equalToConstant: 300).isActive = true
        title.widthAnchor.constraint(lessThanOrEqualToConstant: 272).isActive = true
        view = stack
        filter()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(search)
    }

    private static func separator() -> NSView {
        let line = NSBox()
        line.boxType = .separator
        return line
    }

    private func filter() {
        let query = search.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        shown = query.isEmpty ? candidates : candidates.filter { $0.name.lowercased().contains(query) }
        table.reloadData()
        if !shown.isEmpty { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
        linkButton.isEnabled = !shown.isEmpty
    }

    @objc private func searchChanged() { filter() }

    @objc private func linkSelected() {
        let row = table.selectedRow
        guard shown.indices.contains(row) else { return }
        onLink?(shown[row].id)
    }

    @objc private func newPersonClicked() { onNewPerson?() }

    @objc private func cancelClicked() { onClose?() }

    private func moveSelection(by delta: Int) {
        guard !shown.isEmpty else { return }
        let row = min(max(table.selectedRow + delta, 0), shown.count - 1)
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }
}

extension PersonChooserController: NSSearchFieldDelegate {
    func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): moveSelection(by: 1)
        case #selector(NSResponder.moveUp(_:)): moveSelection(by: -1)
        case #selector(NSResponder.insertNewline(_:)): linkSelected()
        case #selector(NSResponder.insertTab(_:)): onNext?()
        case #selector(NSResponder.cancelOperation(_:)): onClose?()
        default: return false
        }
        return true
    }
}

extension PersonChooserController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in _: NSTableView) -> Int { shown.count }

    func tableView(_: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        let candidate = shown[row]
        let avatar = AvatarView(text: String(candidate.name.prefix(1)).uppercased(), color: candidate.color, size: 20)
        let name = NSTextField(labelWithString: candidate.name)
        name.font = .systemFont(ofSize: 13)
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let detail = NSTextField(labelWithString: candidate.detail)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.setContentCompressionResistancePriority(.required, for: .horizontal)
        let stack = NSStackView(views: [avatar, name, NSView(), detail])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 6)
        return stack
    }
}
