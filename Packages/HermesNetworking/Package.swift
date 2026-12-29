// swift-tools-version: 6.2
import PackageDescription

// Dashboard REST client, sign-in flows (password broker, browser/OIDC loopback, session token), token refresh,
// Keychain account storage.
let package = Package(
    name: "HermesNetworking",
    platforms: [.iOS(.v26), .macOS(.v26), .watchOS(.v26)],
    products: [.library(name: "HermesNetworking", targets: ["HermesNetworking"])],
    dependencies: [.package(path: "../HermesCore"), .package(path: "../HermesChat")],
    targets: [
        .target(name: "HermesNetworking", dependencies: ["HermesCore"]),
        .testTarget(name: "HermesNetworkingTests", dependencies: ["HermesNetworking", "HermesCore"]),
        // Talks to a real dashboard; every test is skipped unless HERMES_LIVE=1 (set by `scripts/test.sh live`).
        .testTarget(
            name: "HermesNetworkingIntegrationTests",
            dependencies: [
                "HermesNetworking", "HermesCore",
                .product(name: "HermesGateway", package: "HermesChat"),
                .product(name: "HermesChat", package: "HermesChat"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
