import AppKit

struct PersonRecording {
    let item: RecordingItem
    let seconds: Double
}

struct PersonIndex {
    struct Entry {
        let item: RecordingItem
        let labels: [UUID: [String]]
    }

    let entries: [Entry]

    static func build(items: [RecordingItem], hostID: UUID?, registry: SpeakerRegistering?) -> Self {
        Self(entries: items.compactMap { item in
            guard let meta = RecordingMetadataStore.load(from: PathUtils.metaPath(for: item.mergedPath)),
                  let speakers = meta.speakers else { return nil }
            let labels = people(in: speakers, automatic: meta.allowsAutomaticNames, hostID: hostID, registry: registry)
            return labels.isEmpty ? nil : Entry(item: item, labels: labels)
        })
    }

    static func people(
        in speakers: [String: RecordingMetadata.SpeakerMeta], automatic: Bool, hostID: UUID?, registry: SpeakerRegistering?
    ) -> [UUID: [String]] {
        var result: [UUID: [String]] = [:]
        for (label, meta) in speakers {
            let id: UUID?
            if label == "You" {
                id = hostID
            } else if let stored = meta.registryId, registry?.speaker(byId: stored) != nil {
                id = stored
            } else if automatic, !meta.noAuto, let embedding = meta.embedding {
                id = registry?.matchSpeaker(embedding: embedding)?.entry.id
            } else {
                id = nil
            }
            guard let id, label == "You" || id != hostID else { continue }
            result[id, default: []].append(label)
        }
        return result.mapValues { $0.sorted() }
    }

    func count(of id: UUID) -> Int {
        entries.filter { $0.labels[id] != nil }.count
    }

    func entries(withAll ids: Set<UUID>) -> [Entry] {
        guard !ids.isEmpty else { return [] }
        return entries.filter { entry in ids.allSatisfy { entry.labels[$0] != nil } }
            .sorted { $0.item.timestamp > $1.item.timestamp }
    }

    func recordings(withAll ids: Set<UUID>) -> [PersonRecording] {
        entries(withAll: ids).map { entry in
            let labels = ids.flatMap { entry.labels[$0] ?? [] }
            let segments = (try? SRTParser.parse(contentsOf: entry.item.transcriptPath))?.segments ?? []
            return PersonRecording(item: entry.item, seconds: SpeakerSidebar.speech(labels: labels, segments: segments).duration)
        }
    }
}

enum PersonRecordings {
    static func speechText(_ seconds: Double) -> String {
        guard seconds >= 60 else { return seconds > 0 ? "\(Int(seconds.rounded())) s of speech" : "" }
        return "\(Int((seconds / 60).rounded())) min of speech"
    }
}

enum PersonStyle {
    static func initials(_ name: String) -> String {
        let words = name.split(separator: " ").prefix(2)
        let letters = words.compactMap(\.first).map(String.init).joined()
        return letters.isEmpty ? "?" : letters.uppercased()
    }

    static func distinctInitials(_ names: [String]) -> [String] {
        var used = Set<String>()
        return names.map { name in
            var letters = initials(name)
            if used.contains(letters), letters.count == 1, let word = name.split(separator: " ").first, word.count > 1 {
                letters = String(word.prefix(2)).uppercased()
            }
            used.insert(letters)
            return letters
        }
    }

    static func color(for entry: SpeakerEntry, index: Int) -> NSColor {
        BrandColors.speakerColor(entry.color, index: index)
    }
}

final class PersonCellView: NSTableCellView {
    private let avatarHolder = NSView()
    private var avatar: AvatarView?
    private let name = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        name.lineBreakMode = .byTruncatingTail
        detail.font = .systemFont(ofSize: 11)
        detail.lineBreakMode = .byTruncatingTail
        let text = NSStackView(views: [name, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        for view in [avatarHolder, text] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            avatarHolder.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            avatarHolder.centerYAnchor.constraint(equalTo: centerYAnchor),
            avatarHolder.widthAnchor.constraint(equalToConstant: 28),
            avatarHolder.heightAnchor.constraint(equalToConstant: 28),
            text.leadingAnchor.constraint(equalTo: avatarHolder.trailingAnchor, constant: 10),
            text.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -18),
            text.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("PersonCellView is built in code only")
    }

    func configure(name text: String, detail subtitle: String, color: NSColor, dimmed: Bool, initials: String? = nil) {
        name.stringValue = text
        detail.stringValue = subtitle
        name.font = .systemFont(ofSize: 13, weight: dimmed ? .regular : .medium)
        avatar?.removeFromSuperview()
        let view = AvatarView(text: initials ?? PersonStyle.initials(text), color: color, size: 28)
        avatarHolder.addSubview(view)
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: avatarHolder.centerXAnchor),
            view.centerYAnchor.constraint(equalTo: avatarHolder.centerYAnchor)
        ])
        avatar = view
        self.dimmed = dimmed
        applyStyle()
    }

    private var dimmed = false

    private func applyStyle() {
        let selected = backgroundStyle == .emphasized
        name.textColor = selected ? .white : (dimmed ? .secondaryLabelColor : .labelColor)
        detail.textColor = selected ? NSColor.white.withAlphaComponent(0.85) : .secondaryLabelColor
        avatar?.ring = selected
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { applyStyle() }
    }
}

final class PeopleHeaderCellView: NSTableCellView {
    let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = Typography.sectionHeader
        label.textColor = .tertiaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("PeopleHeaderCellView is built in code only")
    }
}

final class PersonDetailView: NSView {
    var onRename: (() -> Void)?
    var onMerge: (() -> Void)?
    var onOpenRecording: ((String) -> Void)?
    var onForgetCallName: ((String) -> Void)?
    var onForgetVoice: (() -> Void)?

    private let avatarHolder = NSView()
    private var avatar: AvatarView?
    private let title = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private let actionButton = NSButton(title: "Rename\u{2026}", target: nil, action: nil)
    private let namesSection = PersonDetailView.sectionLabel("Names in calls")
    private let namesBox = GroupBoxView()
    private let namesStack = NSStackView()
    private let namesNote = NSTextField(wrappingLabelWithString: "")
    private let voiceSection = PersonDetailView.sectionLabel("Voice")
    private let forgetVoiceButton = NSButton(title: "Forget Voice\u{2026}", target: nil, action: nil)
    private let voiceBox = GroupBoxView()
    private let samples = NSTextField(labelWithString: "")
    private let recordingsSection = PersonDetailView.sectionLabel("Recordings")
    private let recordingsBox = GroupBoxView()
    private let recordingsTable = NSTableView()
    private let recordingsScroll = NSScrollView()
    private let placeholderLabel = NSTextField(labelWithString: "")
    private var recordingsHeight = NSLayoutConstraint()
    private var rows: [PersonRecording] = []
    private var shownSubject: Set<UUID>?
    private var shownRecordings: [String]?
    private var mergeMode = false
    private var emptyText = "No recordings yet."
    private var recordingsBelowVoice = NSLayoutConstraint()
    private var recordingsBelowHeader = NSLayoutConstraint()
    private var voiceBelowNames = NSLayoutConstraint()
    private var voiceBelowHeader = NSLayoutConstraint()

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title.font = .systemFont(ofSize: 24, weight: .bold)
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitle.font = .systemFont(ofSize: 13)
        subtitle.textColor = .secondaryLabelColor
        subtitle.lineBreakMode = .byTruncatingTail
        subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        actionButton.bezelStyle = .push
        if #available(macOS 26.0, *) { actionButton.bezelStyle = .glass }
        actionButton.target = self
        actionButton.action = #selector(actionClicked)
        buildVoiceBox()
        buildNamesBox()
        buildRecordingsTable()
        let names = NSStackView(views: [title, subtitle])
        names.orientation = .vertical
        names.alignment = .leading
        names.spacing = 2
        for view in [avatarHolder, names, actionButton, namesSection, namesBox, namesNote, voiceSection, voiceBox,
                     recordingsSection, recordingsBox] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let content = layoutGuide()
        recordingsBelowVoice = recordingsSection.topAnchor.constraint(equalTo: voiceBox.bottomAnchor, constant: 28)
        recordingsBelowHeader = recordingsSection.topAnchor.constraint(equalTo: avatarHolder.bottomAnchor, constant: 40)
        voiceBelowNames = voiceSection.topAnchor.constraint(equalTo: namesNote.bottomAnchor, constant: 28)
        voiceBelowHeader = voiceSection.topAnchor.constraint(equalTo: avatarHolder.bottomAnchor, constant: 40)
        NSLayoutConstraint.activate([
            avatarHolder.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            avatarHolder.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            avatarHolder.widthAnchor.constraint(equalToConstant: 64),
            avatarHolder.heightAnchor.constraint(equalToConstant: 64),
            names.leadingAnchor.constraint(equalTo: avatarHolder.trailingAnchor, constant: 16),
            names.centerYAnchor.constraint(equalTo: avatarHolder.centerYAnchor),
            names.trailingAnchor.constraint(lessThanOrEqualTo: actionButton.leadingAnchor, constant: -12),
            actionButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -38),
            actionButton.centerYAnchor.constraint(equalTo: avatarHolder.centerYAnchor),
            namesSection.topAnchor.constraint(equalTo: avatarHolder.bottomAnchor, constant: 40),
            namesSection.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            namesBox.topAnchor.constraint(equalTo: namesSection.bottomAnchor, constant: 8),
            namesBox.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            namesBox.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            namesNote.topAnchor.constraint(equalTo: namesBox.bottomAnchor, constant: 6),
            namesNote.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            namesNote.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            voiceBelowHeader,
            voiceSection.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            voiceBox.topAnchor.constraint(equalTo: voiceSection.bottomAnchor, constant: 8),
            voiceBox.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            voiceBox.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            recordingsBelowVoice,
            recordingsSection.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            recordingsBox.topAnchor.constraint(equalTo: recordingsSection.bottomAnchor, constant: 8),
            recordingsBox.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            recordingsBox.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            recordingsBox.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -24),
            recordingsHeight
        ])
    }

    private func buildRecordingsTable() {
        let column = NSTableColumn(identifier: PersonRecordingCell.identifier)
        recordingsTable.addTableColumn(column)
        recordingsTable.headerView = nil
        recordingsTable.style = .plain
        recordingsTable.backgroundColor = .clear
        recordingsTable.rowHeight = PersonRecordingCell.height
        recordingsTable.intercellSpacing = .zero
        recordingsTable.gridStyleMask = []
        recordingsTable.selectionHighlightStyle = .none
        recordingsTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        recordingsTable.dataSource = self
        recordingsTable.delegate = self
        recordingsTable.target = self
        recordingsTable.action = #selector(recordingClicked)
        recordingsTable.setAccessibilityLabel("Recordings")
        recordingsScroll.documentView = recordingsTable
        recordingsScroll.drawsBackground = false
        recordingsScroll.hasVerticalScroller = true
        recordingsScroll.autohidesScrollers = true
        recordingsScroll.borderType = .noBorder
        placeholderLabel.font = .systemFont(ofSize: 12)
        placeholderLabel.textColor = .tertiaryLabelColor
        for view in [recordingsScroll, placeholderLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            recordingsBox.addSubview(view)
        }
        recordingsHeight = recordingsBox.heightAnchor.constraint(equalToConstant: 40)
        recordingsHeight.priority = NSLayoutConstraint.Priority(450)
        NSLayoutConstraint.activate([
            recordingsScroll.topAnchor.constraint(equalTo: recordingsBox.topAnchor),
            recordingsScroll.bottomAnchor.constraint(equalTo: recordingsBox.bottomAnchor),
            recordingsScroll.leadingAnchor.constraint(equalTo: recordingsBox.leadingAnchor, constant: 12),
            recordingsScroll.trailingAnchor.constraint(equalTo: recordingsBox.trailingAnchor, constant: -12),
            placeholderLabel.leadingAnchor.constraint(equalTo: recordingsBox.leadingAnchor, constant: 12),
            placeholderLabel.centerYAnchor.constraint(equalTo: recordingsBox.centerYAnchor)
        ])
    }

    @objc private func recordingClicked() {
        let row = recordingsTable.clickedRow
        guard rows.indices.contains(row) else { return }
        onOpenRecording?(rows[row].item.mergedPath)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("PersonDetailView is built in code only")
    }

    private func layoutGuide() -> NSLayoutGuide {
        let guide = NSLayoutGuide()
        addLayoutGuide(guide)
        let width = guide.widthAnchor.constraint(equalToConstant: 520)
        width.priority = NSLayoutConstraint.Priority(490)
        NSLayoutConstraint.activate([
            guide.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 40),
            guide.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -40),
            width
        ])
        return guide
    }

    private static func sectionLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = Typography.sectionHeader
        label.textColor = .tertiaryLabelColor
        return label
    }

    private func buildVoiceBox() {
        let heading = NSTextField(labelWithString: "Voice samples")
        heading.font = .systemFont(ofSize: 13)
        let detail = NSTextField(wrappingLabelWithString:
            "Lets the app name this person in calls without names. Each recording you confirm adds one.")
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        samples.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        samples.textColor = .secondaryLabelColor
        samples.setContentCompressionResistancePriority(.required, for: .horizontal)
        forgetVoiceButton.controlSize = .small
        forgetVoiceButton.bezelStyle = .push
        forgetVoiceButton.target = self
        forgetVoiceButton.action = #selector(forgetVoiceClicked)
        let text = NSStackView(views: [heading, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        let trailing = NSStackView(views: [samples, forgetVoiceButton])
        trailing.orientation = .horizontal
        trailing.spacing = 10
        trailing.setContentCompressionResistancePriority(.required, for: .horizontal)
        for view in [text, trailing] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            voiceBox.addSubview(view)
        }
        NSLayoutConstraint.activate([
            text.topAnchor.constraint(equalTo: voiceBox.topAnchor, constant: 8),
            text.bottomAnchor.constraint(equalTo: voiceBox.bottomAnchor, constant: -8),
            text.leadingAnchor.constraint(equalTo: voiceBox.leadingAnchor, constant: 12),
            trailing.leadingAnchor.constraint(greaterThanOrEqualTo: text.trailingAnchor, constant: 16),
            trailing.trailingAnchor.constraint(equalTo: voiceBox.trailingAnchor, constant: -12),
            trailing.centerYAnchor.constraint(equalTo: voiceBox.centerYAnchor)
        ])
    }

    private func buildNamesBox() {
        namesStack.orientation = .vertical
        namesStack.alignment = .leading
        namesStack.spacing = 0
        namesStack.translatesAutoresizingMaskIntoConstraints = false
        namesBox.addSubview(namesStack)
        namesNote.font = .systemFont(ofSize: 11)
        namesNote.textColor = .secondaryLabelColor
        NSLayoutConstraint.activate([
            namesStack.topAnchor.constraint(equalTo: namesBox.topAnchor, constant: 2),
            namesStack.bottomAnchor.constraint(equalTo: namesBox.bottomAnchor, constant: -2),
            namesStack.leadingAnchor.constraint(equalTo: namesBox.leadingAnchor, constant: 12),
            namesStack.trailingAnchor.constraint(equalTo: namesBox.trailingAnchor, constant: -8)
        ])
    }

    private func setCallNames(_ callNames: [String], personName: String) {
        namesStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, callName) in callNames.enumerated() {
            if index > 0 {
                let line = NSBox()
                line.boxType = .separator
                namesStack.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: namesStack.widthAnchor).isActive = true
            }
            let label = NSTextField(labelWithString: callName)
            label.font = .systemFont(ofSize: 13)
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let remove = PersonCallNameButton(title: "", target: self, action: #selector(forgetCallNameClicked(_:)))
            remove.callName = callName
            remove.bezelStyle = .circular
            remove.controlSize = .small
            remove.image = NSImage(systemSymbolName: "minus", accessibilityDescription: "Stop using \(callName)")
            remove.toolTip = "Stop using this name"
            let row = NSStackView(views: [label, NSView(), remove])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.translatesAutoresizingMaskIntoConstraints = false
            row.heightAnchor.constraint(equalToConstant: 34).isActive = true
            namesStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: namesStack.widthAnchor).isActive = true
        }
        namesNote.stringValue = "A call participant with one of these names shows as \(personName)."
        let hasNames = !callNames.isEmpty
        for view in [namesSection, namesBox, namesNote] { view.isHidden = !hasNames }
        voiceBelowNames.isActive = false
        voiceBelowHeader.isActive = false
        voiceBelowNames.isActive = hasNames
        voiceBelowHeader.isActive = !hasNames
    }

    @objc private func forgetCallNameClicked(_ sender: PersonCallNameButton) {
        onForgetCallName?(sender.callName)
    }

    @objc private func forgetVoiceClicked() {
        onForgetVoice?()
    }

    func show(subject: Set<UUID>, name: String, color: NSColor, recordings: Int?, samples count: Int, callNames: [String] = []) {
        let sameSubject = subject == shownSubject && !mergeMode
        mergeMode = false
        emptyText = "No recordings yet."
        setAvatar(PersonStyle.initials(name), color: color)
        title.stringValue = name
        actionButton.title = "Rename\u{2026}"
        samples.stringValue = "\(count) of \(SpeakerRegistry.maxFingerprints)"
        forgetVoiceButton.isHidden = count == 0
        setSubtitle(recordings: recordings, seconds: nil)
        for view in [voiceSection, voiceBox, recordingsSection, recordingsBox] { view.isHidden = false }
        setCallNames(callNames, personName: name)
        recordingsBelowHeader.isActive = false
        recordingsBelowVoice.isActive = true
        shownSubject = subject
        if !sameSubject { setRecordings(nil) }
    }

    func showSelection(subject: Set<UUID>, names: [String]) {
        let count = subject.count
        let sameSubject = subject == shownSubject && mergeMode
        mergeMode = true
        setAvatar("\(count)", color: .systemGray)
        title.stringValue = "\(count) people selected"
        subtitle.stringValue = names.joined(separator: ", ")
        actionButton.title = "Merge\u{2026}"
        for view in [voiceSection, voiceBox, namesSection, namesBox, namesNote] { view.isHidden = true }
        for view in [recordingsSection, recordingsBox] { view.isHidden = false }
        recordingsBelowVoice.isActive = false
        recordingsBelowHeader.isActive = true
        emptyText = "No recording has all of them."
        shownSubject = subject
        if !sameSubject { setRecordings(nil) }
    }

    func setSubtitle(recordings: Int?, seconds: Double?) {
        guard let recordings else {
            subtitle.stringValue = ""
            return
        }
        let heard = recordings == 1 ? "Heard in 1 recording" : "Heard in \(recordings) recordings"
        let speech = seconds.map(PersonRecordings.speechText) ?? ""
        subtitle.stringValue = speech.isEmpty ? heard : heard + "  \u{00B7}  " + speech
    }

    func setRecordings(_ recordings: [PersonRecording]?) {
        let key = recordings?.map { "\($0.item.mergedPath)|\($0.seconds)|\($0.item.title ?? "")" }
        if let key, key == shownRecordings { return }
        shownRecordings = key
        rows = recordings ?? []
        placeholderLabel.stringValue = recordings == nil ? "Loading\u{2026}" : emptyText
        placeholderLabel.isHidden = !rows.isEmpty
        recordingsScroll.isHidden = rows.isEmpty
        recordingsHeight.constant = rows.isEmpty ? 40 : CGFloat(rows.count) * PersonRecordingCell.height
        recordingsTable.reloadData()
        recordingsTable.scrollRowToVisible(0)
    }

    private func setAvatar(_ text: String, color: NSColor) {
        avatar?.removeFromSuperview()
        let view = AvatarView(text: text, color: color, size: 64)
        avatarHolder.addSubview(view)
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: avatarHolder.centerXAnchor),
            view.centerYAnchor.constraint(equalTo: avatarHolder.centerYAnchor)
        ])
        avatar = view
    }

    @objc private func actionClicked() {
        if mergeMode { onMerge?() } else { onRename?() }
    }
}

extension PersonDetailView: NSTableViewDataSource, NSTableViewDelegate {
    private static let relativeDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    func numberOfRows(in _: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let recording = rows[row]
        let item = recording.item
        let cell = tableView.makeView(withIdentifier: PersonRecordingCell.identifier, owner: nil) as? PersonRecordingCell
            ?? PersonRecordingCell()
        let meta = [Self.relativeDate.string(from: item.timestamp), item.isImported ? item.importedFilename : item.sourceAppName]
            .compactMap { $0 }.joined(separator: " \u{00B7} ")
        cell.configure(
            title: item.title ?? item.importedFilename ?? item.fullDateTimeString, detail: meta,
            trailing: recording.seconds > 0 ? DetailText.timeText(recording.seconds) + " of speech" : "",
            separator: row < rows.count - 1
        )
        return cell
    }

    func tableView(_: NSTableView, shouldSelectRow _: Int) -> Bool {
        false
    }
}

private final class PersonRecordingCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("PersonRecording")
    static let height: CGFloat = 48

    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let trailingLabel = NSTextField(labelWithString: "")
    private let line = NSBox()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.identifier
        titleLabel.font = .systemFont(ofSize: 13)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        trailingLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        trailingLabel.textColor = .secondaryLabelColor
        trailingLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let text = NSStackView(views: [titleLabel, detailLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        line.boxType = .custom
        line.borderWidth = 0
        line.fillColor = Palette.separator
        for view in [text, trailingLabel, line] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: leadingAnchor),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
            trailingLabel.leadingAnchor.constraint(greaterThanOrEqualTo: text.trailingAnchor, constant: 12),
            trailingLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            trailingLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
            line.heightAnchor.constraint(equalToConstant: 1)
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("PersonRecordingCell is built in code only")
    }

    func configure(title: String, detail: String, trailing: String, separator: Bool) {
        titleLabel.stringValue = title
        detailLabel.stringValue = detail
        trailingLabel.stringValue = trailing
        line.isHidden = !separator
        setAccessibilityLabel([title, detail, trailing].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

final class PersonCallNameButton: NSButton {
    var callName = ""
}
