import Foundation

public final class PipelineDebugLogger: @unchecked Sendable {
    private var sections = [String]()
    private var header = ""

    public func setHeader(model: String, transcriptWords: Int) {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        header = """
            # Summary Pipeline Debug Log
            Generated: \(timestamp)
            Model: \(model)
            Transcript words: \(transcriptWords)
            """
    }

    public func logPhase(
        name: String,
        systemPrompt: String,
        userPrompt: String,
        output: String,
        duration: TimeInterval
    ) {
        let outputWords = output.split(separator: " ").count
        let section = """

            ---

            ## Phase: \(name)

            ### System Prompt
            \(systemPrompt)

            ### User Prompt
            \(userPrompt)

            ### Model Output
            \(output)

            ### Stats
            - Output length: \(output.count) chars, \(outputWords) words
            - Duration: \(String(format: "%.1f", duration))s
            """
        sections.append(section)
    }

    public func write(to path: String) throws {
        let content = header + "\n" + sections.joined(separator: "\n")
        try RecordingFiles.write(to: path) { try content.write(toFile: path, atomically: true, encoding: .utf8) }
    }

    public var hasContent: Bool { !sections.isEmpty }
}
