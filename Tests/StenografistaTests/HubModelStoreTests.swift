import Foundation
@testable import Stenografista
import Testing

struct HubModelStoreTests {
    private let model = PinnedHubModel(
        repoId: "test-org/not-on-the-hub",
        revision: "0000000000000000000000000000000000000000",
        files: ["config.json": "1111111111111111111111111111111111111111", "weights.safetensors": String(repeating: "a", count: 64)]
    )

    private func makeCache(etags: [String: String], commit: String = "9999999999999999999999999999999999999999") throws -> URL {
        let base = FileManager.default.temporaryDirectory.appending(path: "hub-store-\(UUID().uuidString)")
        let repo = base.appending(path: "models/\(model.repoId)")
        let metadata = repo.appending(path: ".cache/huggingface/download")
        try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
        for (name, etag) in etags {
            try Data("x".utf8).write(to: repo.appending(path: name))
            try "\(commit)\n\(etag)\n1785916281.0\n".write(
                to: metadata.appending(path: "\(name).metadata"), atomically: true, encoding: .utf8
            )
        }
        return base
    }

    @Test func aCacheWithEveryPinnedEtagLoadsWithoutTheHub() async throws {
        let base = try makeCache(etags: model.files)
        defer { try? FileManager.default.removeItem(at: base) }
        let directory = try await HubModelStore.directory(for: model, downloadBase: base)
        #expect(directory.standardizedFileURL == base.appending(path: "models/\(model.repoId)").standardizedFileURL)
    }

    @Test func aCacheFromAnotherCommitWithTheSameFilesCounts() throws {
        let base = try makeCache(etags: model.files, commit: "8888888888888888888888888888888888888888")
        defer { try? FileManager.default.removeItem(at: base) }
        #expect(HubModelStore.missingFiles(model, in: base.appending(path: "models/\(model.repoId)")).isEmpty)
    }

    @Test func aMissingFileOrMetadataOrAnotherEtagIsReported() throws {
        let base = try makeCache(etags: ["config.json": "2222222222222222222222222222222222222222"])
        defer { try? FileManager.default.removeItem(at: base) }
        let repo = base.appending(path: "models/\(model.repoId)")
        #expect(HubModelStore.missingFiles(model, in: repo) == ["config.json", "weights.safetensors"])

        try Data("x".utf8).write(to: repo.appending(path: "weights.safetensors"))
        let pinnedEtag = try #require(model.files["config.json"])
        try "x\n\(pinnedEtag)\n0\n".write(
            to: repo.appending(path: ".cache/huggingface/download/config.json.metadata"), atomically: true, encoding: .utf8
        )
        #expect(HubModelStore.missingFiles(model, in: repo) == ["weights.safetensors"])
    }

    @Test func everySummaryModelChoiceIsPinned() {
        for choice in Config.summaryModelChoices {
            #expect(HubModelPins.summaryModels[choice.id]?.repoId == choice.id)
        }
        #expect(HubModelPins.summaryModels.count == Config.summaryModelChoices.count)
    }

    @Test func pinsNameFullCommitsAndContentHashes() {
        let all = [HubModelPins.gigaAMv3, HubModelPins.forcedAligner] + HubModelPins.summaryModels.values
        for pin in all {
            #expect(pin.revision.count == 40, "\(pin.repoId)")
            #expect(!pin.files.isEmpty, "\(pin.repoId)")
            for etag in pin.files.values {
                #expect(etag.count == 40 || etag.count == 64, "\(pin.repoId): \(etag)")
            }
        }
    }
}
