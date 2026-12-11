// swift-tools-version:6.2
import Foundation
import PackageDescription

let testingFrameworkPath: String = {
    let platformFrameworks = "Platforms/MacOSX.platform/Developer/Library/Frameworks"
    var candidates: [String] = []
    if let developerDir = ProcessInfo.processInfo.environment["DEVELOPER_DIR"], !developerDir.isEmpty {
        candidates.append("\(developerDir)/\(platformFrameworks)")
    }
    candidates.append("/Applications/Xcode.app/Contents/Developer/\(platformFrameworks)")
    let cltPath = "/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
    return candidates.first { FileManager.default.fileExists(atPath: "\($0)/Testing.framework") } ?? cltPath
}()

let package = Package(
    name: "Stenografista",
    platforms: [
        .macOS("14.2")
    ],
    products: [
        .library(name: "Stenografista", targets: ["Stenografista"]),
        .executable(name: "stenografista-mcp", targets: ["StenografistaMCP"])
    ],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.17.7", traits: []),
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", from: "1.0.0"),
        .package(url: "https://github.com/SimplyDanny/SwiftLintPlugins", from: "0.63.2"),
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0"),
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", from: "3.31.3"),
        .package(url: "https://github.com/ml-explore/mlx-swift", .upToNextMinor(from: "0.31.3")),
        .package(url: "https://github.com/huggingface/swift-huggingface.git", from: "0.9.0"),
        .package(url: "https://github.com/huggingface/swift-transformers", from: "1.1.6"),
        .package(url: "https://github.com/soniqo/speech-swift.git", revision: "a64e863213050403e4b2d4deb289282c646fc7f0"),
        .package(url: "https://github.com/pantafive/gigaam-swift", .upToNextMinor(from: "0.1.0"))
    ],
    targets: [
        .target(
            name: "CrashHandler",
            path: "Sources/CrashHandler",
            publicHeadersPath: "include"
        ),
        .target(
            name: "BrowserBridgeKit",
            path: "Sources/BrowserBridgeKit"
        ),
        .executableTarget(
            name: "StenografistaBrowserHost",
            dependencies: ["BrowserBridgeKit"],
            path: "Sources/StenografistaBrowserHost"
        ),
        .target(
            name: "Stenografista",
            dependencies: [
                "BrowserBridgeKit",
                "CrashHandler",
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "WhisperKit", package: "argmax-oss-swift"),
                .product(name: "Sparkle", package: "Sparkle"),
                .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "MLXHuggingFace", package: "mlx-swift-lm"),
                .product(name: "HuggingFace", package: "swift-huggingface"),
                .product(name: "Tokenizers", package: "swift-transformers"),
                .product(name: "Hub", package: "swift-transformers"),
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "Qwen3ASR", package: "speech-swift"),
                .product(name: "AudioCommon", package: "speech-swift"),
                .product(name: "GigaAM", package: "gigaam-swift")
            ],
            path: "Sources/Stenografista"
        ),
        .target(
            name: "MCPBridge",
            path: "Sources/MCPBridge"
        ),
        .executableTarget(
            name: "StenografistaMCP",
            dependencies: ["MCPBridge"],
            path: "Sources/StenografistaMCP"
        ),
        .executableTarget(
            name: "StenografistaApp",
            dependencies: ["BrowserBridgeKit", "Stenografista"],
            path: "Sources/StenografistaApp"
        ),
        .testTarget(
            name: "StenografistaTests",
            dependencies: [
                "BrowserBridgeKit",
                "Stenografista",
                "MCPBridge",
                .product(name: "AudioCommon", package: "speech-swift"),
                .product(name: "GigaAM", package: "gigaam-swift")
            ],
            path: "Tests/StenografistaTests",
            exclude: ["Fixtures"],
            swiftSettings: [
                .unsafeFlags(["-F", testingFrameworkPath])
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-F", testingFrameworkPath,
                    "-Xlinker", "-rpath", "-Xlinker", testingFrameworkPath
                ])
            ]
        )
    ],
    swiftLanguageModes: [.v5]
)
