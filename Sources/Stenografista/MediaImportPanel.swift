import AppKit
import UniformTypeIdentifiers

enum MediaImportPanel {
    static let contentTypes: [UTType] = [.audio, .movie, .audiovisualContent]

    static func present(in window: NSWindow, onSelection: @escaping @MainActor ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.title = "Import Audio or Video"
        panel.prompt = "Import"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = contentTypes
        panel.beginSheetModal(for: window) { response in
            guard response == .OK else { return }
            Task { @MainActor in
                onSelection(panel.urls)
            }
        }
    }

    static func importableURLs(_ urls: [URL]) -> [URL] {
        urls.filter { url in
            guard url.isFileURL, !url.hasDirectoryPath,
                  let type = UTType(filenameExtension: url.pathExtension) else { return false }
            return contentTypes.contains { type.conforms(to: $0) }
        }
    }

    static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        // NSURL is the only class the pasteboard reads file URLs as
        // swiftlint:disable:next legacy_objc_type
        pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
}
