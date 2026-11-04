// swift-tools-version: 6.4
// The Mac modules with I/O, one target each; the target dependencies are the module rules of
// docs/architecture/overview.md.
import PackageDescription

let package = Package(
    name: "DeliaKit",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "DeliaStore", targets: ["DeliaStore"]),
        .library(name: "DeliaAudio", targets: ["DeliaAudio"]),
    ],
    dependencies: [.package(path: "../DeliaCore")],
    targets: [
        .target(name: "DeliaStore", dependencies: ["DeliaCore"]),
        .target(name: "DeliaAudio", dependencies: ["DeliaCore"]),
        .testTarget(name: "DeliaStoreTests", dependencies: ["DeliaStore", "DeliaCore"]),
        .testTarget(name: "DeliaAudioTests", dependencies: ["DeliaAudio"]),
    ]
)
