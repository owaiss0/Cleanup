// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Cleanup",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "CleanupCore"),
        .executableTarget(name: "Cleanup", dependencies: ["CleanupCore"]),
        .executableTarget(name: "CleanupRunner", dependencies: ["CleanupCore"]),
        .testTarget(name: "CleanupCoreTests", dependencies: ["CleanupCore"])
    ]
)
