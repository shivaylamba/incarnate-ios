// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ConversationCore",
    platforms: [.macOS(.v15), .iOS("26.0")],
    products: [
        .library(name: "ConversationCore", targets: ["ConversationCore"]),
        .executable(name: "edge-score", targets: ["EdgeScore"])
    ],
    targets: [
        .target(name: "ConversationCore"),
        .executableTarget(name: "EdgeScore", dependencies: ["ConversationCore"]),
        .testTarget(name: "ConversationCoreTests", dependencies: ["ConversationCore"])
    ]
)
