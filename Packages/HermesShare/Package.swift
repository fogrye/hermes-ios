// swift-tools-version: 6.2
import PackageDescription

// What the Share extension and the app agree on: the hand-off folder in the App Group (what a share holds and which
// chat it is for), the snapshot of agents and recent chats the app leaves for the share sheet, the `hermes://share`
// link, and the reader that turns what another app shares into text, links and staged files. Foundation, ImageIO and
// UniformTypeIdentifiers only; no UI, no network, no credentials.
let package = Package(
    name: "HermesShare",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [.library(name: "HermesShare", targets: ["HermesShare"])],
    targets: [
        .target(name: "HermesShare"),
        .testTarget(name: "HermesShareTests", dependencies: ["HermesShare"]),
    ],
    swiftLanguageModes: [.v6]
)
