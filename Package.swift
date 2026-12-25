// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "tinycast-kill-process",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(name: "KillProcess"),
        .testTarget(name: "KillProcessTests", dependencies: ["KillProcess"], path: "tests/KillProcessTests"),
    ]
)
