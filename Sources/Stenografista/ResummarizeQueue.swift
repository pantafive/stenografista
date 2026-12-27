import Foundation

public struct PendingResummarize: Codable, Sendable {
    private enum CodingKeys: String, CodingKey { case mergedPath, srtPath, settings }

    let id = UUID()
    public let mergedPath: String
    public let srtPath: String
    public let settings: RecordingMetadata.SummarySettings

    public init(mergedPath: String, srtPath: String, settings: RecordingMetadata.SummarySettings) {
        self.mergedPath = mergedPath
        self.srtPath = srtPath
        self.settings = settings
    }
}

enum ResummarizeQueueStore {
    private static var fileURL: URL {
        let dir = NSHomeDirectory() + "/Library/Application Support/Stenografista"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return URL(fileURLWithPath: dir + "/pending_resummarize.json")
    }

    static func load() -> [PendingResummarize] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        return (try? JSONDecoder().decode([PendingResummarize].self, from: data)) ?? []
    }

    static func save(_ queue: [PendingResummarize]) {
        guard let data = try? JSONEncoder().encode(queue) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
