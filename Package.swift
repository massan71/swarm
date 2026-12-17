// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Swarm",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Swarm",
            path: "Sources/Swarm",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
