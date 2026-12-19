// swift-tools-version: 6.2
// Linden — open-source file organizer for macOS
// SPDX-License-Identifier: GPL-3.0-or-later
import PackageDescription

let package = Package(
    name: "Linden",
    // macOS 26 is the first release with Apple's on-device Foundation Models.
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "LindenCore", targets: ["LindenCore"]),
        .library(name: "LindenModels", targets: ["LindenModels"]),
        .executable(name: "LindenApp", targets: ["LindenApp"]),
        .executable(name: "linden", targets: ["linden"]),
    ],
    dependencies: [
        // Disable FoundationModelsIntegration so macOS 26 SDK builds cleanly;
        // Linden uses MLXLLM + MLXGuidedGeneration strictly offline from verified weights.
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", exact: "3.33.0", traits: []),
        // Local directory tokenizer loader only (no Hub network downloads).
        .package(url: "https://github.com/huggingface/swift-transformers", exact: "1.4.0"),
    ],
    targets: [
        .target(name: "LindenCore"),
        .target(
            name: "LindenModels",
            dependencies: [
                "LindenCore",
                .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "MLXGuidedGeneration", package: "mlx-swift-lm"),
                .product(name: "MLXHuggingFace", package: "mlx-swift-lm"),
                .product(name: "Tokenizers", package: "swift-transformers"),
            ]
        ),
        .executableTarget(name: "LindenApp", dependencies: ["LindenCore", "LindenModels"]),
        .executableTarget(name: "linden", dependencies: ["LindenCore", "LindenModels"]),
        .testTarget(name: "LindenCoreTests", dependencies: ["LindenCore", "LindenModels"]),
    ]
)
