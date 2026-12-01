import Foundation
import Hub
import Qwen3ASR

public struct PinnedHubModel: Sendable, Equatable {
    public let repoId: String
    public let revision: String
    public let files: [String: String]
}

public enum HubModelPins {
    public static let gigaAMv3 = PinnedHubModel(
        repoId: "kruatech/gigaam-v3-mlx",
        revision: "2478743c1c449a468ee163bc3030170d1a2e81fb",
        files: [
            "checksums.sha256": "253ab624b3ba496d038c8d4615550949f3ccd906",
            "hann_window.f32.bin": "834a6744851a775dbb1831e9e17f0f702599b4d52c1d97d7638b3f170824419f",
            "manifest.json": "a22e424c6f409db365a095f909104a8f4590935b",
            "mel_filterbank_mel_freq.f32.bin": "e9425a25940359fb85efeaf6651f81679971a1c46bec1af3aba943ec8a5fd793",
            "tokenizer.model": "828c12c991019eef952a960661f25a92d6ad279591e2ea466b4aeddf1d20a18a",
            "tokenizer_vocab.json": "141ec73394d8f8b7dcb45eabf74dad314d00d3ce",
            "weights.fp16.safetensors": "2ff6d955a61003e0d3cb2155be36c14aa3df69c879713f30880ddd07d71fde21"
        ]
    )

    public static let forcedAligner = PinnedHubModel(
        repoId: ForcedAlignerVariant.mlx4bit.rawValue,
        revision: "f0e9f12a0ddbcb5f1e1b7f0339090628f1cede1d",
        files: [
            "config.json": "7b9883fe52d0ba896773687a7fdad38eacab062d",
            "merges.txt": "31349551d90c7606f325fe0f11bbb8bd5fa0d7c7",
            "model.safetensors": "8187bcb2ab9046cbb274559523d21f60249410ccc561682bc5860b07101c5568",
            "quantize_config.json": "20ba9d363146422572ef706429cee64895d572d3",
            "tokenizer_config.json": "3df92df83b22342e36a7b11cf9a70de2a2996bec",
            "vocab.json": "4783fe10ac3adce15ac8f358ef5462739852c569"
        ]
    )

    public static let summaryModels: [String: PinnedHubModel] = [
        "mlx-community/Qwen3-4B-Instruct-2507-4bit": PinnedHubModel(
            repoId: "mlx-community/Qwen3-4B-Instruct-2507-4bit",
            revision: "50d427756c6b1b2fe0c0a10f67fbda1fc8e82c1b",
            files: [
                "added_tokens.json": "b54f9135e44c1e81047e8d05cb027af8bc039eed",
                "chat_template.jinja": "a18870ad4ba26ac6c43758fc506c1bb6ff206bb4",
                "config.json": "ce8b8eccd1cdf6d8a30767f58e8ff858dd15eab5",
                "generation_config.json": "432531a002c181a19de338313d2375e9d7494d7e",
                "merges.txt": "31349551d90c7606f325fe0f11bbb8bd5fa0d7c7",
                "model.safetensors": "2a73c6c248601ab904e035548abd8e6abb65ea27dcb5f342fb0a8910eb44173f",
                "model.safetensors.index.json": "4741a210f9920c2949ca73bbb2a7ce9583e7fd83",
                "special_tokens_map.json": "ac23c0aaa2434523c494330aeb79c58395378103",
                "tokenizer.json": "aeb13307a71acd8fe81861d94ad54ab689df773318809eed3cbe794b4492dae4",
                "tokenizer_config.json": "474bbcd82077828bdec32b8dbc1826cdff2a792a",
                "vocab.json": "4783fe10ac3adce15ac8f358ef5462739852c569"
            ]
        ),
        "mlx-community/Qwen3-8B-4bit-AWQ": PinnedHubModel(
            repoId: "mlx-community/Qwen3-8B-4bit-AWQ",
            revision: "1d526a9141746d45bfaccb04f7a2b51f0c01d090",
            files: [
                "added_tokens.json": "b54f9135e44c1e81047e8d05cb027af8bc039eed",
                "config.json": "04c1f6fb83863e3845d512861ce48d7ba02a51e8",
                "merges.txt": "31349551d90c7606f325fe0f11bbb8bd5fa0d7c7",
                "model.safetensors": "9f4a300268403d9f981d27a39701271b905fd2f3b5ab6145c986413bac1b2002",
                "model.safetensors.index.json": "d28689e60dd4e7e952bed55b1ea8d90150a8669e",
                "special_tokens_map.json": "ac23c0aaa2434523c494330aeb79c58395378103",
                "tokenizer.json": "aeb13307a71acd8fe81861d94ad54ab689df773318809eed3cbe794b4492dae4",
                "tokenizer_config.json": "7345216a0785dc7086e8c245b2a9d3896ce2b756",
                "vocab.json": "4783fe10ac3adce15ac8f358ef5462739852c569"
            ]
        ),
        "mlx-community/Qwen3-14B-4bit": PinnedHubModel(
            repoId: "mlx-community/Qwen3-14B-4bit",
            revision: "a4d9b2df59d2c150bef02fcbe0d91046b7ca33a4",
            files: [
                "added_tokens.json": "b54f9135e44c1e81047e8d05cb027af8bc039eed",
                "config.json": "38386939cee12ed747ace23c207f2d1f1ea111e5",
                "merges.txt": "31349551d90c7606f325fe0f11bbb8bd5fa0d7c7",
                "model-00001-of-00002.safetensors": "5795efcfc7c96fd273e600562e8b111bfcc427415de9001d0a07e70cd99cff19",
                "model-00002-of-00002.safetensors": "2814562d654fe2d541fd4682804a0ccaa400e79701872c8e9f5998cf9481fdf8",
                "model.safetensors.index.json": "7ca9a1b8e12ec323d0c74fb3bc3cbf8269aaabdc",
                "special_tokens_map.json": "ac23c0aaa2434523c494330aeb79c58395378103",
                "tokenizer.json": "aeb13307a71acd8fe81861d94ad54ab689df773318809eed3cbe794b4492dae4",
                "tokenizer_config.json": "7345216a0785dc7086e8c245b2a9d3896ce2b756",
                "vocab.json": "4783fe10ac3adce15ac8f358ef5462739852c569"
            ]
        )
    ]
}

public enum HubModelStoreError: Error, LocalizedError {
    case incompleteDownload(repoId: String, revision: String, missing: [String])

    public var errorDescription: String? {
        switch self {
        case let .incompleteDownload(repoId, revision, missing):
            return "\(repoId)@\(revision.prefix(8)): download finished without \(missing.joined(separator: ", "))"
        }
    }
}

public enum HubModelStore {
    public static func directory(
        for model: PinnedHubModel,
        downloadBase: URL,
        progressHandler: @escaping (Progress) -> Void = { _ in /* no-op */ }
    ) async throws -> URL {
        let hub = HubApi(downloadBase: downloadBase)
        let repo = Hub.Repo(id: model.repoId)
        let local = hub.localRepoLocation(repo)
        if missingFiles(model, in: local).isEmpty {
            return local
        }
        let directory = try await hub.snapshot(
            from: repo, revision: model.revision, matching: model.files.keys.sorted(),
            progressHandler: progressHandler
        )
        let missing = missingFiles(model, in: directory)
        guard missing.isEmpty else {
            throw HubModelStoreError.incompleteDownload(repoId: model.repoId, revision: model.revision, missing: missing)
        }
        return directory
    }

    static func missingFiles(_ model: PinnedHubModel, in directory: URL) -> [String] {
        let metadata = directory.appending(path: ".cache/huggingface/download")
        let fm = FileManager.default
        return model.files.keys.sorted().filter { name in
            guard fm.fileExists(atPath: directory.appending(path: name).path),
                  let text = try? String(contentsOf: metadata.appending(path: "\(name).metadata"), encoding: .utf8)
            else { return true }
            let lines = text.components(separatedBy: .newlines)
            return lines.count < 2 || lines[1].trimmingCharacters(in: .whitespaces) != model.files[name]
        }
    }
}
