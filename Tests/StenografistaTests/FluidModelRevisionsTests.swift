import FluidAudio
@testable import Stenografista
import Testing

struct FluidModelRevisionsTests {
    @Test func everyRepositoryLoadedFromMainHasPinnedRevision() {
        FluidModelRevisions.apply()
        let expected: [Repo: String] = [
            .nemotron3Diarization: "25a90f97f254428d4b30374b76af9c74fdee8327",
            .vad: "b419383c55c110e2c9271fa6ee0ea83d03c70d96",
            .parakeetUltra: "95eaa59a39d4394f047a4dc5cce480388a60d1b6"
        ]
        #expect(FluidModelRevisions.pins == expected)
        for (repo, revision) in expected {
            #expect(ModelRegistry.revisionOverrides[repo.remotePath] == revision)
            #expect(repo.revision == "main", "FluidAudio now pins \(repo) itself; drop the override or re-measure")
        }
    }
}
