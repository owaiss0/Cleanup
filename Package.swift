// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Cleanup",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "CleanupCore"),
        .executableTarget(name: "Cleanup", dependencies: ["CleanupCore"]),
        .executableTarget(name: "CleanupRunner", dependencies: ["CleanupCore"]),
        .testTarget(name: "CleanupCoreTests", dependencies: ["CleanupCore"]),
        .testTarget(name: "CleanupUITests", dependencies: ["Cleanup", "CleanupCore"])
    ]
)
