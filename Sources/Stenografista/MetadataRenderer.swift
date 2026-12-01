import Foundation

// MARK: - MetadataRenderer

public enum MetadataRenderer {
    // MARK: - Public API

    public static func render(_ meta: RecordingMetadata) -> String {
        var output = ""

        func appendHeading(_ text: String) {
            output += "<div class=\"meta-heading\">\(HTMLRenderer.escapeHTML(text))</div>\n"
        }

        func appendField(_ label: String, _ value: String) {
            let l = HTMLRenderer.escapeHTML(label)
            let v = HTMLRenderer.escapeHTML(value)
            output += "<div class=\"meta-field\"><span class=\"meta-label\">\(l)</span> <span class=\"meta-value\">\(v)</span></div>\n"
        }

        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .full
        dateFormatter.timeStyle = .medium
        appendHeading("Recording")
        appendField("Created", dateFormatter.string(from: meta.createdAt))
        if let build = meta.appBuild {
            appendField("App Build", build)
        }

        if let app = meta.sourceApp {
            appendHeading("Source App")
            appendField("Name", app.name)
            appendField("Bundle ID", app.bundleID)
        }

        if let stt = meta.stt {
            appendHeading("Transcription (STT)")
            appendField("Model", stt.model)
            appendField("Language", stt.language ?? "auto-detect")
        }

        if let summary = meta.summary {
            appendHeading("Summary")
            appendField("Model", summary.model)
            appendField("Language", summary.language ?? "auto-detect")
            if let customPrompt = summary.customPrompt, !customPrompt.isEmpty {
                appendField("Custom prompt", customPrompt)
            }
        }

        return output
    }
}
