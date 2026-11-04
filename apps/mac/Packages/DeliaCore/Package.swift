// swift-tools-version: 6.4
// The Mac `core` module: the pure rules, with no I/O, no clock and no OS calls (docs/architecture/overview.md).
import PackageDescription

let package = Package(
    name: "DeliaCore",
    platforms: [.macOS(.v26)],
    products: [.library(name: "DeliaCore", targets: ["DeliaCore"])],
    targets: [
        .target(name: "DeliaCore"),
        .testTarget(name: "DeliaCoreTests", dependencies: ["DeliaCore"]),
    ]
)
