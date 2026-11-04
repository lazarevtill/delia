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
        .library(name: "DeliaSpeech", targets: ["DeliaSpeech"]),
    ],
    dependencies: [.package(path: "../DeliaCore")],
    targets: [
        .target(name: "DeliaStore", dependencies: ["DeliaCore"]),
        .target(name: "DeliaAudio", dependencies: ["DeliaCore"]),
        .target(name: "DeliaSpeech", dependencies: ["DeliaCore"]),
        .testTarget(name: "DeliaStoreTests", dependencies: ["DeliaStore", "DeliaCore"]),
        .testTarget(name: "DeliaAudioTests", dependencies: ["DeliaAudio"]),
        .testTarget(name: "DeliaSpeechTests", dependencies: ["DeliaSpeech", "DeliaAudio", "DeliaStore", "DeliaCore"]),
    ]
)
