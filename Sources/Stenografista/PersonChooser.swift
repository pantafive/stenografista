import AppKit

final class PersonChooserController: NSViewController {
    struct Candidate {
        let id: UUID
        let name: String
        let color: NSColor
        let detail: String
    }

    var onLink: ((UUID) -> Void)?
    var onNewPerson: ((String) -> Void)?
    var onNext: (() -> Void)?
    var onClose: (() -> Void)?

    private let heading: String
    private let footnote: String?
    private let defaultName: String
    private let candidates: [Candidate]
    private var shown: [Candidate] = []
    private let search = NSSearchField()
    private let table = NSTableView()
    private let linkButton = NSButton(title: "Link", target: nil, action: nil)
    private let nameField = NSTextField()
    private let addButton = NSButton(title: "Add", target: nil, action: nil)
    private var chooseStack = NSStackView()
    private var createStack = NSStackView()

    init(heading: String, footnote: String?, defaultName: String?, candidates: [Candidate], suggested: UUID?) {
        self.heading = heading
        self.footnote = footnote
        self.defaultName = defaultName ?? ""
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
        chooseStack = makeChooseStack()
        createStack = makeCreateStack()
        let root = NSStackView(views: [chooseStack, createStack])
        root.orientation = .vertical
        root.alignment = .leading
        root.translatesAutoresizingMaskIntoConstraints = false
        root.widthAnchor.constraint(equalToConstant: 300).isActive = true
        for pane in [chooseStack, createStack] {
            pane.translatesAutoresizingMaskIntoConstraints = false
            pane.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        }
        view = root
        filter()
        showCreate(candidates.isEmpty)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(createStack.isHidden ? search : nameField)
    }

    private func makeChooseStack() -> NSStackView {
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

        let title = defaultName.isEmpty ? "New Person\u{2026}" : "New Person \u{201C}\(defaultName)\u{201D}\u{2026}"
        let newPerson = NSButton(title: title, target: self, action: #selector(newPersonClicked))
        newPerson.bezelStyle = .push
        newPerson.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        newPerson.imagePosition = .imageLeading
        newPerson.lineBreakMode = .byTruncatingMiddle
        newPerson.widthAnchor.constraint(lessThanOrEqualToConstant: 272).isActive = true

        linkButton.target = self
        linkButton.action = #selector(linkSelected)
        let newPersonRow = NSStackView()
        newPersonRow.orientation = .horizontal
        newPersonRow.setViews([newPerson], in: .center)
        return pane(title: heading, body: [search, scroll, Self.separator(), newPersonRow], actions: [cancelButton(), linkButton])
    }

    private func makeCreateStack() -> NSStackView {
        nameField.placeholderString = "Name"
        nameField.stringValue = defaultName
        nameField.delegate = self
        nameField.setAccessibilityLabel("Name")
        addButton.target = self
        addButton.action = #selector(addClicked)
        let back = NSButton(title: "Back", target: self, action: #selector(backClicked))
        let leading: NSButton = candidates.isEmpty ? cancelButton() : back
        return pane(title: "New Person", body: [nameField], actions: [leading, addButton])
    }

    private func pane(title: String, body: [NSView], actions: [NSButton]) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 14, weight: .bold)
        label.lineBreakMode = .byTruncatingTail
        var views: [NSView] = [label] + body
        if let footnote {
            let note = NSTextField(wrappingLabelWithString: footnote)
            note.font = .systemFont(ofSize: 11)
            note.textColor = .secondaryLabelColor
            views.append(note)
        }
        let buttons = NSStackView(views: [NSView()] + actions)
        buttons.orientation = .horizontal
        buttons.spacing = 8
        views.append(buttons)
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        for view in views where view !== label && !(view is NSButton) {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true
        }
        label.widthAnchor.constraint(lessThanOrEqualToConstant: 272).isActive = true
        return stack
    }

    private func cancelButton() -> NSButton {
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelClicked))
        cancel.keyEquivalent = "\u{1b}"
        return cancel
    }

    private static func separator() -> NSView {
        let line = NSBox()
        line.boxType = .separator
        return line
    }

    private func showCreate(_ create: Bool) {
        chooseStack.isHidden = create
        createStack.isHidden = !create
        linkButton.keyEquivalent = create ? "" : "\r"
        addButton.keyEquivalent = create ? "\r" : ""
        updateAddButton()
        view.layoutSubtreeIfNeeded()
        preferredContentSize = view.fittingSize
        view.window?.makeFirstResponder(create ? nameField : search)
        if create { nameField.currentEditor()?.selectAll(nil) }
    }

    private var typedName: String { nameField.stringValue.trimmingCharacters(in: .whitespaces) }

    private func updateAddButton() { addButton.isEnabled = !typedName.isEmpty }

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

    @objc private func newPersonClicked() { showCreate(true) }

    @objc private func backClicked() { showCreate(false) }

    @objc private func addClicked() {
        guard !typedName.isEmpty else { return }
        onNewPerson?(typedName)
    }

    @objc private func cancelClicked() { onClose?() }

    private func moveSelection(by delta: Int) {
        guard !shown.isEmpty else { return }
        let row = min(max(table.selectedRow + delta, 0), shown.count - 1)
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }
}

extension PersonChooserController: NSSearchFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSTextField === nameField { updateAddButton() }
    }

    func control(_ control: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
        if control === nameField {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): addClicked()
            case #selector(NSResponder.cancelOperation(_:)): onClose?()
            default: return false
            }
            return true
        }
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
