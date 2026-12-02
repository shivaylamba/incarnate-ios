// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ConversationCore",
    platforms: [.macOS(.v15), .iOS("26.0")],
    products: [
        .library(name: "ConversationCore", targets: ["ConversationCore"]),
        .executable(name: "edge-score", targets: ["EdgeScore"]),
        .executable(name: "extract-eval", targets: ["ExtractEval"])
    ],
    targets: [
        .target(name: "ConversationCore"),
        .executableTarget(name: "EdgeScore", dependencies: ["ConversationCore"]),
        // Development-only: host evaluation of GGUF extraction against Fixtures/TranscriptGold.json.
        .executableTarget(name: "ExtractEval", dependencies: ["ConversationCore"]),
        .testTarget(name: "ConversationCoreTests", dependencies: ["ConversationCore"])
    ]
)
