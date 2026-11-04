// swift-tools-version: 6.2
import PackageDescription

// Device services behind protocols: voice-note recording, on-device / server transcription, attachment loading,
// browser sign-in presentation, haptics. iOS frameworks only; no third-party code.
let package = Package(
    name: "HermesMedia",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [.library(name: "HermesMedia", targets: ["HermesMedia"])],
    dependencies: [.package(path: "../HermesCore")],
    targets: [
        .target(name: "HermesMedia", dependencies: ["HermesCore"]),
        .testTarget(name: "HermesMediaTests", dependencies: ["HermesMedia", "HermesCore"]),
    ],
    swiftLanguageModes: [.v6]
)
