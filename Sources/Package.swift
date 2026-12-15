// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SuishengKit",
    platforms: [.iOS(.v15)],
    products: [.library(name: "SuishengKit", targets: ["SuishengKit"])],
    targets: [
        .target(name: "SuishengKit", path: ".",
                exclude: ["App/TongchuanApp.swift", "App/Assets.xcassets"],
                sources: ["Core", "App", "Embedded"],
                swiftSettings: [.define("SUISHENG_EMBEDDED")])
    ]
)
