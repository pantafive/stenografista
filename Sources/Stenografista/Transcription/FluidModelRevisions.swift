import FluidAudio

public enum FluidModelRevisions {
    public static let nemotronDiarizer = "25a90f97f254428d4b30374b76af9c74fdee8327"
    public static let sileroVad = "b419383c55c110e2c9271fa6ee0ea83d03c70d96"
    public static let parakeetUltra = "95eaa59a39d4394f047a4dc5cce480388a60d1b6"

    public static let pins: [Repo: String] = [
        .nemotron3Diarization: nemotronDiarizer,
        .vad: sileroVad,
        .parakeetUltra: parakeetUltra
    ]

    public static func apply() { _ = applied }

    private static let applied: Void = {
        for (repo, revision) in pins {
            ModelRegistry.revisionOverrides[repo.remotePath] = revision
        }
    }()
}
