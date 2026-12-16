// swift-tools-version: 5.9
import PackageDescription

// VoiceLab is a module-test project. It is intentionally independent from the
// Tongchuan app target so module results cannot be mistaken for World Freetalk
// host evidence. The host IPA is not built or modified by this package.
let package = Package(
    name: "VoiceLab",
    platforms: [.macOS(.v13), .iOS(.v15)],
    products: [
        .library(name: "VoiceLabCore", targets: ["VoiceLabCore"]),
        .executable(name: "VoiceLabCLI", targets: ["VoiceLabCLI"])
    ],
    targets: [
        .target(name: "VoiceLabCore", path: "Sources/VoiceLabCore"),
        .executableTarget(
            name: "VoiceLabCLI",
            dependencies: ["VoiceLabCore"],
            path: "Sources/VoiceLabCLI"
        ),
        .testTarget(
            name: "VoiceLabCoreTests",
            dependencies: ["VoiceLabCore"],
            path: "Tests/VoiceLabCoreTests"
        )
    ]
)
