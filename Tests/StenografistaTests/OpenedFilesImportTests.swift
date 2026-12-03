import Foundation
@testable import Stenografista
import Testing

@Suite("Files opened from the Dock")
struct OpenedFilesImportTests {
    @Test("Audio and video files are imported, everything else is ignored")
    func keepsOnlyMedia() {
        let urls = ["call.m4a", "voice.mp3", "meeting.mov", "clip.mp4", "notes.txt", "photo.jpg"]
            .map { URL(fileURLWithPath: "/tmp/" + $0) }
        let kept = MediaImportPanel.importableURLs(urls).map(\.lastPathComponent)
        #expect(kept == ["call.m4a", "voice.mp3", "meeting.mov", "clip.mp4"])
    }

    @Test("Folders and web links are not imported")
    func rejectsFoldersAndLinks() {
        let folder = URL(fileURLWithPath: "/tmp/recordings.m4a", isDirectory: true)
        let link = URL(string: "https://example.com/call.m4a")
        #expect(MediaImportPanel.importableURLs([folder, link].compactMap { $0 }).isEmpty)
    }
}
