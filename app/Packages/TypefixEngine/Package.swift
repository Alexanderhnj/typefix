// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "TypefixEngine",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TypefixEngine", targets: ["TypefixEngine"]),
        .executable(name: "engine-cli", targets: ["engine-cli"]),
    ],
    dependencies: [
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", exact: "3.32.3"),
        .package(url: "https://github.com/huggingface/swift-transformers", from: "1.4.0"),
    ],
    targets: [
        // Hunspell 1.7.2 (MPL 1.1, used unmodified), compiled in so the app has no external dylib.
        .target(
            name: "CHunspell",
            exclude: ["LICENSE.MPL"],
            cxxSettings: [
                .define("HUNSPELL_STATIC"),
            ]
        ),
        .target(
            name: "TypefixEngine",
            dependencies: [
                "CHunspell",
                .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "Tokenizers", package: "swift-transformers"),
            ],
            resources: [.copy("Resources/Dictionaries"), .copy("Resources/lexicon_en.tsv"), .copy("Resources/words_en.txt"), .copy("Resources/misspellings_en.txt"), .copy("Resources/misspellings_da.txt"), .copy("Resources/thesaurus_en.txt"), .copy("Resources/mixups_en.txt")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "engine-cli",
            dependencies: ["TypefixEngine"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "typefix-bench",
            dependencies: ["TypefixEngine"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "TypefixEngineTests",
            dependencies: ["TypefixEngine"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ],
    cxxLanguageStandard: .cxx20
)
