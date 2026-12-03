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
        .library(name: "DeliaNet", targets: ["DeliaNet"]),
        .library(name: "DeliaNotes", targets: ["DeliaNotes"]),
        // The engine stage's measurements; never linked by the app.
        .executable(name: "delia-speech-bench", targets: ["DeliaSpeechBench"]),
        // The system stage's measurements over the production services; never linked by the app.
        .executable(name: "delia-transcription-bench", targets: ["DeliaTranscriptionBench"]),
    ],
    dependencies: [
        .package(path: "../DeliaCore"),
        // Pinned exactly (docs/architecture/dependencies.md). Only the Diarizer trait, for the diagnostic diarizer
        // adapter: no TTS and no text normalization.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.2", traits: ["Diarizer"]),
    ],
    targets: [
        .target(name: "DeliaStore", dependencies: ["DeliaCore"]),
        .target(name: "DeliaAudioRT", linkerSettings: [.linkedFramework("CoreAudio")]),
        .target(name: "DeliaAudioControl", dependencies: ["DeliaAudioRT"]),
        .target(name: "DeliaAudio", dependencies: ["DeliaCore", "DeliaAudioRT", "DeliaAudioControl"]),
        // The diarizer's sherpa-onnx 2.0.1 static libraries, built by apps/mac/scripts/build-sherpa-diarizer.py.
        .binaryTarget(name: "SherpaDiarizationC", path: "Frameworks/SherpaDiarizationC.xcframework"),
        .target(
            name: "DeliaSpeech", dependencies: ["DeliaCore", .product(name: "FluidAudio", package: "FluidAudio"), "SherpaDiarizationC"],
            linkerSettings: [.linkedLibrary("c++"), .linkedFramework("Accelerate"), .linkedFramework("Foundation")]),
        // The rejected FluidAudio diarizer's diagnostic adapter, linked only by the speech tests: the app's Xcode build,
        // which enables no trait of a remote package, never compiles FluidAudio's diarizer.
        .target(name: "DeliaFluidDiarizer", dependencies: ["DeliaSpeech", "DeliaCore", .product(name: "FluidAudio", package: "FluidAudio")]),
        // Model downloads use only system frameworks; no other Delia module is needed.
        .target(name: "DeliaNet"),
        // A note's transcription: the decoder pool's runs, the pipeline's effects, the live worker and the queues that
        // read a recording's WAVs. No module depends back on it.
        .target(name: "DeliaNotes", dependencies: ["DeliaCore", "DeliaStore", "DeliaSpeech", "DeliaAudio"]),
        .executableTarget(name: "DeliaSpeechBench", dependencies: ["DeliaSpeech", "DeliaAudio", "DeliaCore"]),
        // The assembled capture, live, final and diarization path; its release build needs -DDELIA_MEASUREMENTS for
        // capture's measurement-only replay.
        .executableTarget(name: "DeliaTranscriptionBench", dependencies: ["DeliaNotes", "DeliaNet", "DeliaSpeech", "DeliaStore", "DeliaAudio", "DeliaCore"]),
        // The store tests write real WAVs with capture's writer and admit, recover and reconcile them with its WAV
        // functions, which the app passes to the store; the store itself never links audio.
        .testTarget(name: "DeliaStoreTests", dependencies: ["DeliaStore", "DeliaCore", "DeliaAudio"]),
        .testTarget(name: "DeliaAudioTests", dependencies: ["DeliaAudio", "DeliaCore"]),
        .testTarget(name: "DeliaCaptureHardwareTests", dependencies: ["DeliaAudio", "DeliaStore", "DeliaSpeech", "DeliaCore"]),
        // The speech tests read the references as a recording's WAV is read and find the models folder, as the
        // Windows crate's dev-dependencies do; the app never links speech to audio or store this way.
        .testTarget(name: "DeliaSpeechTests", dependencies: ["DeliaSpeech", "DeliaFluidDiarizer", "DeliaAudio", "DeliaStore", "DeliaCore"]),
        .testTarget(name: "DeliaSpeechBenchTests", dependencies: ["DeliaSpeechBench"]),
        .testTarget(name: "DeliaTranscriptionBenchTests", dependencies: ["DeliaTranscriptionBench", "DeliaNotes", "DeliaNet", "DeliaSpeech", "DeliaStore", "DeliaAudio", "DeliaCore"]),
        // The queue tests write real WAVs with capture's writer, as a recording leaves them.
        .testTarget(name: "DeliaNotesTests", dependencies: ["DeliaNotes", "DeliaSpeech", "DeliaStore", "DeliaCore", "DeliaAudio"]),
        // loopback.py is the tests' local HTTP server, started with python3; it is not compiled. The opt-in hardware test
        // of On this Mac's program builds a real summary request with DeliaCore.
        .testTarget(name: "DeliaNetTests", dependencies: ["DeliaNet", "DeliaCore"], exclude: ["loopback.py"]),
    ]
)
