// swift-tools-version: 6.2
import PackageDescription

// Domain models, wire decoding and the service protocols every other layer implements or consumes. No I/O.
let package = Package(
    name: "HermesCore",
    platforms: [.iOS(.v26), .macOS(.v26), .watchOS(.v26)],
    products: [.library(name: "HermesCore", targets: ["HermesCore"])],
    targets: [
        .target(name: "HermesCore"),
        .testTarget(name: "HermesCoreTests", dependencies: ["HermesCore"], resources: [.copy("Fixtures")]),
    ],
    swiftLanguageModes: [.v6]
)
