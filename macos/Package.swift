// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Relay",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(name: "Relay", path: "Sources/Relay"),
    ]
)
