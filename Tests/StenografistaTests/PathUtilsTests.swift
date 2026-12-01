@testable import Stenografista
import Testing

struct PathUtilsTests {
    @Test func derivedPathReplacesTheMergedSuffixOfTheFileName() {
        #expect(PathUtils.transcriptPath(for: "/r/2026-01-15_14-30-00_merged.m4a") == "/r/2026-01-15_14-30-00_transcript.srt")
        #expect(PathUtils.metaPath(for: "/r/2026-01-15_14-30-00_merged.m4a") == "/r/2026-01-15_14-30-00_meta.yaml")
    }

    @Test func derivedPathKeepsMergedInFolderNames() {
        #expect(PathUtils.transcriptPath(for: "/data/e2e_merged_vp/2026-01-15_14-30-00_merged.m4a")
            == "/data/e2e_merged_vp/2026-01-15_14-30-00_transcript.srt")
        #expect(PathUtils.derivedPath(from: "/a_merged/b_merged/x_merged.m4a", suffix: "summary", ext: "md")
            == "/a_merged/b_merged/x_summary.md")
    }

    @Test func derivedPathOfAFileWithoutMergedSuffixAppendsTheSuffix() {
        #expect(PathUtils.transcriptPath(for: "/r/call.m4a") == "/r/call_transcript.srt")
        #expect(PathUtils.transcriptPath(for: "/r/my_merged_notes.m4a") == "/r/my_merged_notes_transcript.srt")
    }
}
