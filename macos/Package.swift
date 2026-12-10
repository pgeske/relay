// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Relay",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/Lakr233/libghostty-spm.git", from: "2.2.2026113001"),
    ],
    targets: [
        .executableTarget(
            name: "Relay",
            dependencies: [
                .product(name: "GhosttyTerminal", package: "libghostty-spm"),
            ],
            path: "Sources/Relay"
        ),
        .testTarget(
            name: "RelayTests",
            dependencies: ["Relay"],
            path: "Tests/RelayTests"
        ),
    ]
)
