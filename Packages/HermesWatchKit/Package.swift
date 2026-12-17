// swift-tools-version: 6.2
import PackageDescription

// What the Apple Watch app is made of, apart from its views: the hand-off from the iPhone, the agents and chats it shows,
// the voice session over the gateway and the watch's settings. The iPhone app links it for the hand-off payload only.
let package = Package(
    name: "HermesWatchKit",
    // The voice screen's status lines and fallback titles live in Resources/Localizable.xcstrings.
    defaultLocalization: "en",
    platforms: [.iOS(.v26), .macOS(.v26), .watchOS(.v26)],
    products: [.library(name: "HermesWatchKit", targets: ["HermesWatchKit"])],
    dependencies: [
        .package(path: "../HermesCore"),
        .package(path: "../HermesNetworking"),
        .package(path: "../HermesChat"),
        .package(path: "../HermesVoice"),
    ],
    targets: [
        .target(
            name: "HermesWatchKit",
            dependencies: [
                "HermesCore", "HermesNetworking", "HermesVoice",
                .product(name: "HermesGateway", package: "HermesChat"),
                .product(name: "HermesChat", package: "HermesChat"),
            ],
            resources: [.process("Resources/Localizable.xcstrings")]
        ),
        .testTarget(name: "HermesWatchKitTests", dependencies: ["HermesWatchKit", "HermesCore"]),
    ],
    swiftLanguageModes: [.v6]
)
