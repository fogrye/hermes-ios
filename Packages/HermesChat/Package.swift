// swift-tools-version: 6.2
import PackageDescription

// HermesGateway: `/api/ws` JSON-RPC client (framing, typed events, server requests, reconnect).
// HermesChat: pure transcript logic (history projection, live-event reducer, content parsing, tool presentation).
let package = Package(
    name: "HermesChat",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "HermesGateway", targets: ["HermesGateway"]),
        .library(name: "HermesChat", targets: ["HermesChat"]),
    ],
    dependencies: [.package(path: "../HermesCore")],
    targets: [
        .target(name: "HermesGateway", dependencies: ["HermesCore"]),
        .target(name: "HermesChat", dependencies: ["HermesCore"]),
        .testTarget(
            name: "HermesChatTests",
            dependencies: ["HermesGateway", "HermesChat", "HermesCore"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
