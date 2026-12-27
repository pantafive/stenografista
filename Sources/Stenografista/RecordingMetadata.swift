import Foundation

public struct RecordingMetadata: Sendable {
    public struct SourceApp: Sendable {
        public let bundleID: String
        public let name: String

        public init(bundleID: String, name: String) {
            self.bundleID = bundleID
            self.name = name
        }

        var displayName: String? {
            guard ["", bundleID, TapScope.family(of: bundleID)].contains(name) else { return name }
            let appName = AudioProcessQuery.appName(bundleID: bundleID)
            return appName.isEmpty ? nil : appName
        }
    }

    public struct STTSettings: Sendable {
        public let model: String
        public let language: String?

        public init(model: String, language: String?) {
            self.model = model
            self.language = language
        }
    }

    public struct SummarySettings: Sendable, Codable {
        public let model: String
        public let language: String?
        public let customPrompt: String?

        public init(model: String, language: String?, customPrompt: String?) {
            self.model = model
            self.language = language
            self.customPrompt = customPrompt
        }
    }

    public struct ProcessingStatus: Sendable, Equatable {
        public enum Terminal: String, Sendable {
            case noSpeech
            case failed
        }
        public var summaryAttempts: Int
        public var terminal: Terminal?
        public var lastReason: String?

        public init(summaryAttempts: Int = 0, terminal: Terminal? = nil, lastReason: String? = nil) {
            self.summaryAttempts = summaryAttempts
            self.terminal = terminal
            self.lastReason = lastReason
        }
    }

    public struct SpeakerMeta: Sendable, Equatable {
        public var registryId: UUID?
        public var embedding: [Float]?
        public var noAuto: Bool
        public var callName: String?
        public var voiceSeconds: Double?

        public init(registryId: UUID? = nil, embedding: [Float]? = nil, noAuto: Bool = false, callName: String? = nil,
                    voiceSeconds: Double? = nil) {
            self.registryId = registryId
            self.embedding = embedding
            self.noAuto = noAuto
            self.callName = callName
            self.voiceSeconds = voiceSeconds
        }
    }

    public var sourceApp: SourceApp?

    public var title: String?

    public var generatedTitle: String?
    var awaitsGeneratedTitle: Bool {
        generatedTitle == nil && (title == nil || titleEditedByUser) && importInfo?.originalTitle == nil
    }

    public var titleEditedByUser: Bool

    public enum DateSource: String, Sendable { case media, file }
    public var dateSource: DateSource?

    public var createdAt: Date

    public var stt: STTSettings?

    public var summary: SummarySettings?

    public var autoSummary = true

    public var summaryLanguage: String?

    public var speakers: [String: SpeakerMeta]?

    public var appBuild: String?

    public var pipelineCancelled: Bool

    public var micRestarts: [MicRestart]?

    public struct ImportInfo: Sendable, Equatable {
        public var originalTitle: String?
        public var originalPath: String?
        public let originalFilename: String
        public let sourceBytes: Int64
        public let sha256: String
        public let importedAt: Date

        public init(originalFilename: String, sourceBytes: Int64, sha256: String, importedAt: Date) {
            self.originalFilename = originalFilename
            self.sourceBytes = sourceBytes
            self.sha256 = sha256
            self.importedAt = importedAt
        }
    }

    mutating func applyImportSource(title: String?, path: String) {
        guard var info = importInfo else { return }
        if let title {
            info.originalTitle = title
            if !titleEditedByUser { self.title = title }
        }
        if info.originalPath.map({ FileManager.default.fileExists(atPath: $0) }) != true { info.originalPath = path }
        importInfo = info
    }

    public var source: String?
    public var importInfo: ImportInfo?
    public var isImported: Bool { source == "import" }

    public var micEchoSegmentsDropped: Int?

    public var diarizerSlotsUsed: Int?
    public var diarizerSaturated = false
    public var diarizerWindowCount: Int?
    public var speakersFromCall = false

    public var allowsAutomaticNames: Bool { !diarizerSaturated }

    public var processing: ProcessingStatus?

    public init(sourceApp: SourceApp? = nil, createdAt: Date = Date()) {
        self.sourceApp = sourceApp
        self.title = nil
        self.generatedTitle = nil
        self.titleEditedByUser = false
        self.createdAt = createdAt
        self.appBuild = buildInfo
        self.pipelineCancelled = false
        self.processing = nil
    }

    // MARK: - YAML Persistence (deprecated — use RecordingMetadataStore)

    static let iso8601: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    @available(*, deprecated, renamed: "RecordingMetadataStore.load(from:)")
    public static func load(from path: String) -> Self? {
        RecordingMetadataStore.load(from: path)
    }

    @available(*, deprecated, renamed: "RecordingMetadataStore.save(_:to:)")
    public static func save(_ metadata: Self, to path: String) throws {
        try RecordingMetadataStore.save(metadata, to: path)
    }

    // MARK: - YAML Serialization

    private func processingYAMLLines() -> [String] {
        guard let p = processing,
              p.summaryAttempts > 0 || p.terminal != nil || p.lastReason != nil else { return [] }
        var lines = ["processing:"]
        if p.summaryAttempts > 0 { lines.append("  summaryAttempts: \(p.summaryAttempts)") }
        if let terminal = p.terminal { lines.append("  terminal: \(terminal.rawValue)") }
        if let reason = p.lastReason { lines.append("  lastReason: \(yamlQuote(reason))") }
        return lines
    }

    private func summaryYAMLLines() -> [String] {
        guard let summary else { return [] }
        var lines = ["summary:", "  model: \(yamlQuote(summary.model))"]
        if let lang = summary.language {
            lines.append("  language: \(yamlQuote(lang))")
        }
        if let customPrompt = summary.customPrompt, !customPrompt.isEmpty {
            lines.append("  customPrompt: \(yamlQuote(customPrompt))")
        }
        return lines
    }

    private func importYAMLLines() -> [String] {
        var lines = source.map { ["source: \(yamlQuote($0))"] } ?? []
        guard let info = importInfo else { return lines }
        lines += [
            "import:",
            "  originalFilename: \(yamlQuote(info.originalFilename))",
            "  sourceBytes: \(info.sourceBytes)",
            "  sha256: \(info.sha256)",
            "  importedAt: \(Self.iso8601.string(from: info.importedAt))"
        ]
        if let title = info.originalTitle { lines.append("  originalTitle: \(yamlQuote(title))") }
        if let path = info.originalPath { lines.append("  originalPath: \(yamlQuote(path))") }
        return lines
    }

    private func micRestartsYAMLLines() -> [String] {
        guard let micRestarts, !micRestarts.isEmpty else { return [] }
        var lines = ["micRestarts:"]
        for (index, restart) in micRestarts.enumerated() {
            let key = "  \(index + 1)"
            lines.append("\(key).at: \(String(format: "%.1f", restart.atSeconds))")
            lines.append("\(key).reason: \(restart.reason.rawValue)")
            if let gap = restart.gapMs { lines.append("\(key).gapMs: \(gap)") }
            if let from = restart.from { lines.append("\(key).from: \(yamlQuote(from))") }
            if let to = restart.to { lines.append("\(key).to: \(yamlQuote(to))") }
        }
        return lines
    }

    private func speakersYAMLLines() -> [String] {
        var lines: [String] = []
        if let speakers, !speakers.isEmpty {
            lines.append("speakers:")
            for label in speakers.keys.sorted() {
                // label comes from speakers.keys, so lookup always succeeds
                // swiftlint:disable:next force_unwrapping
                let meta = speakers[label]!
                if let id = meta.registryId {
                    lines.append("  \(label).registry: \(id.uuidString)")
                }
                if let emb = meta.embedding {
                    let embStr = emb.map { String(format: "%.6f", $0) }.joined(separator: ",")
                    lines.append("  \(label).embedding: \(embStr)")
                }
                if meta.noAuto {
                    lines.append("  \(label).noAuto: true")
                }
                if let callName = meta.callName {
                    lines.append("  \(label).callName: \(yamlQuote(callName))")
                }
                if let seconds = meta.voiceSeconds {
                    lines.append("  \(label).voiceSeconds: \(String(format: "%.1f", seconds))")
                }
                if meta.registryId == nil, meta.embedding == nil, !meta.noAuto, meta.callName == nil {
                    lines.append("  \(label).present: true")
                }
            }
        }
        return lines
    }

    public func toYAML() -> String {
        var lines: [String] = []

        lines.append("createdAt: \(Self.iso8601.string(from: createdAt))")

        lines += dateSource.map { ["dateSource: \($0.rawValue)"] } ?? []

        if let appBuild {
            lines.append("appBuild: \(yamlQuote(appBuild))")
        }

        if let app = sourceApp {
            lines.append("sourceApp:")
            lines.append("  bundleID: \(yamlQuote(app.bundleID))")
            lines.append("  name: \(yamlQuote(app.name))")
        }

        if let title {
            lines.append("title: \(yamlQuote(title))")
        }

        if let generatedTitle {
            lines.append("generatedTitle: \(yamlQuote(generatedTitle))")
        }

        if titleEditedByUser {
            lines.append("titleEditedByUser: true")
        }

        if pipelineCancelled {
            lines.append("pipelineCancelled: true")
        }

        lines.append(contentsOf: processingYAMLLines())
        lines.append(contentsOf: micRestartsYAMLLines())
        lines.append(contentsOf: importYAMLLines())
        lines.append(contentsOf: micEchoSegmentsDropped.map { ["micEchoSegmentsDropped: \($0)"] } ?? [])
        lines.append(contentsOf: diarizerSlotsUsed.map { ["diarizerSlotsUsed: \($0)", "diarizerSaturated: \(diarizerSaturated)"] } ?? [])
        lines.append(contentsOf: diarizerWindowCount.map { ["diarizerWindowCount: \($0)"] } ?? [])
        lines.append(contentsOf: speakersFromCall ? ["speakersFromCall: true"] : [])

        if let stt {
            lines.append("stt:")
            lines.append("  model: \(yamlQuote(stt.model))")
            if let lang = stt.language {
                lines.append("  language: \(yamlQuote(lang))")
            }
        }

        lines.append(contentsOf: summaryYAMLLines())
        lines.append(contentsOf: autoSummary ? [] : ["autoSummary: false"])

        if let summaryLanguage {
            lines.append("summaryLanguage: \(yamlQuote(summaryLanguage))")
        }

        lines.append(contentsOf: speakersYAMLLines())

        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - YAML Parsing (minimal, for this specific structure)

    public static func parse(yaml text: String) -> Self? {
        let lines = text.components(separatedBy: .newlines)
        var dict: [String: String] = [:]
        var currentSection: String?

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }

            let isIndented = line.hasPrefix("  ") || line.hasPrefix("\t")

            if !isIndented {
                if let colonIdx = trimmed.firstIndex(of: ":") {
                    let key = String(trimmed[trimmed.startIndex..<colonIdx]).trimmingCharacters(in: .whitespaces)
                    let value = String(trimmed[trimmed.index(after: colonIdx)...]).trimmingCharacters(in: .whitespaces)
                    if value.isEmpty {
                        currentSection = key
                    } else {
                        dict[key] = yamlUnquote(value)
                        currentSection = nil
                    }
                }
            } else if let section = currentSection {
                if let colonIdx = trimmed.firstIndex(of: ":") {
                    let key = yamlUnquote(String(trimmed[trimmed.startIndex..<colonIdx]).trimmingCharacters(in: .whitespaces))
                    let value = yamlUnquote(String(trimmed[trimmed.index(after: colonIdx)...]).trimmingCharacters(in: .whitespaces))
                    dict["\(section).\(key)"] = value
                }
            }
        }

        guard let dateStr = dict["createdAt"],
              let date = iso8601.date(from: dateStr) else {
            if dict.isEmpty { return nil }
            var meta = Self(createdAt: Date(timeIntervalSince1970: 0))
            populateFields(&meta, from: dict)
            return meta
        }

        var meta = Self(createdAt: date)
        populateFields(&meta, from: dict)
        return meta
    }

    private static func parseImportInfo(_ dict: [String: String]) -> ImportInfo? {
        guard let name = dict["import.originalFilename"],
              let bytes = dict["import.sourceBytes"].flatMap({ Int64($0) }),
              let sha = dict["import.sha256"],
              let date = dict["import.importedAt"].flatMap({ iso8601.date(from: $0) }) else { return nil }
        var info = ImportInfo(originalFilename: name, sourceBytes: bytes, sha256: sha, importedAt: date)
        info.originalTitle = dict["import.originalTitle"]
        info.originalPath = dict["import.originalPath"]
        return info
    }

    private static func parseMicRestarts(_ dict: [String: String]) -> [MicRestart]? {
        var restarts: [MicRestart] = []
        var index = 1
        while let at = dict["micRestarts.\(index).at"].flatMap(Double.init) {
            let key = "micRestarts.\(index)"
            let reason = dict["\(key).reason"].flatMap(MicRestart.Reason.init(rawValue:)) ?? .configurationChange
            restarts.append(MicRestart(
                atSeconds: at, gapMs: dict["\(key).gapMs"].flatMap { Int($0) },
                from: dict["\(key).from"], to: dict["\(key).to"], reason: reason
            ))
            index += 1
        }
        return restarts.isEmpty ? nil : restarts
    }

    private static func populateFields(_ meta: inout Self, from dict: [String: String]) {
        if let bundleID = dict["sourceApp.bundleID"], let name = dict["sourceApp.name"] {
            meta.sourceApp = SourceApp(bundleID: bundleID, name: name)
        }

        meta.dateSource = dict["dateSource"].flatMap(DateSource.init(rawValue:))

        meta.appBuild = dict["appBuild"]

        meta.title = dict["title"]
        meta.generatedTitle = dict["generatedTitle"]
        meta.titleEditedByUser = dict["titleEditedByUser"] == "true"
        meta.pipelineCancelled = dict["pipelineCancelled"] == "true"

        let attempts = Int(dict["processing.summaryAttempts"] ?? "") ?? 0
        let terminal = dict["processing.terminal"].flatMap(ProcessingStatus.Terminal.init(rawValue:))
        let reason = dict["processing.lastReason"]
        if attempts > 0 || terminal != nil || reason != nil {
            meta.processing = ProcessingStatus(summaryAttempts: attempts, terminal: terminal, lastReason: reason)
        }

        if let model = dict["stt.model"] {
            meta.stt = STTSettings(model: model, language: dict["stt.language"])
        }

        if let model = dict["summary.model"] {
            meta.summary = SummarySettings(
                model: model,
                language: dict["summary.language"],
                customPrompt: dict["summary.customPrompt"]
            )
        }

        meta.autoSummary = dict["autoSummary"] != "false"
        meta.summaryLanguage = dict["summaryLanguage"]
        meta.micRestarts = parseMicRestarts(dict)
        meta.micEchoSegmentsDropped = dict["micEchoSegmentsDropped"].flatMap { Int($0) }
        meta.diarizerSlotsUsed = dict["diarizerSlotsUsed"].flatMap { Int($0) }
        meta.diarizerSaturated = dict["diarizerSaturated"] == "true"
        meta.diarizerWindowCount = dict["diarizerWindowCount"].flatMap { Int($0) }
        meta.speakersFromCall = dict["speakersFromCall"] == "true"
        meta.source = dict["source"]
        meta.importInfo = parseImportInfo(dict)

        var speakerLabels = Set<String>()
        for key in dict.keys where key.hasPrefix("speakers.") {
            let rest = String(key.dropFirst("speakers.".count))
            if let dotIdx = rest.lastIndex(of: ".") {
                speakerLabels.insert(String(rest[..<dotIdx]))
            }
        }
        if !speakerLabels.isEmpty {
            var speakers: [String: SpeakerMeta] = [:]
            for label in speakerLabels {
                let registryStr = dict["speakers.\(label).registry"]
                let embStr = dict["speakers.\(label).embedding"]
                let registryId = registryStr.flatMap { UUID(uuidString: $0) }
                let embedding: [Float]? = embStr?.components(separatedBy: ",")
                    .compactMap { Float($0.trimmingCharacters(in: .whitespaces)) }
                let noAuto = dict["speakers.\(label).noAuto"] == "true"
                speakers[label] = SpeakerMeta(registryId: registryId, embedding: embedding, noAuto: noAuto,
                                              callName: dict["speakers.\(label).callName"],
                                              voiceSeconds: dict["speakers.\(label).voiceSeconds"].flatMap { Double($0) })
            }
            meta.speakers = speakers
        }
    }
}

// MARK: - YAML String Helpers

private func yamlQuote(_ value: String) -> String {
    let needsQuoting = value.contains(":") || value.contains("#") ||
        value.contains("\"") || value.contains("'") ||
        value.hasPrefix(" ") || value.hasSuffix(" ") ||
        value.contains("\n")
    if needsQuoting {
        let escaped = value
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "\"\(escaped)\""
    }
    return value
}

private func yamlUnquote(_ value: String) -> String {
    if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
        let inner = String(value.dropFirst().dropLast())
        return inner
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\\"", with: "\"")
    }
    if value.hasPrefix("'"), value.hasSuffix("'"), value.count >= 2 {
        return String(value.dropFirst().dropLast())
    }
    return value
}
