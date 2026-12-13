// swift-tools-version: 6.2
import PackageDescription

// The voice-conversation engine: speech logic, server audio streams, recognizers, the audio engine and the conversation
// state machines. Builds for iOS, macOS (tests) and watchOS; no third-party code.
let package = Package(
    name: "HermesVoice",
    platforms: [.iOS(.v26), .macOS(.v26), .watchOS(.v26)],
    products: [.library(name: "HermesVoice", targets: ["HermesVoice"])],
    dependencies: [.package(path: "../HermesCore")],
    targets: [
        .target(name: "HermesVoice", dependencies: ["HermesCore"]),
        .testTarget(name: "HermesVoiceTests", dependencies: ["HermesVoice", "HermesCore"], resources: [.copy("Fixtures")]),
    ],
    swiftLanguageModes: [.v6]
)
