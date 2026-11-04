// swift-tools-version: 6.2
import PackageDescription

// HermesMarkdown: block-level Markdown parser + code tokenizer (Foundation only).
// HermesMarkdownUI: SwiftUI rendering of the parsed blocks.
let package = Package(
    name: "HermesMarkdown",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "HermesMarkdown", targets: ["HermesMarkdown"]),
        .library(name: "HermesMarkdownUI", targets: ["HermesMarkdownUI"]),
    ],
    targets: [
        .target(name: "HermesMarkdown"),
        .target(name: "HermesMarkdownUI", dependencies: ["HermesMarkdown"]),
        .testTarget(name: "HermesMarkdownTests", dependencies: ["HermesMarkdown", "HermesMarkdownUI"]),
    ],
    swiftLanguageModes: [.v6]
)
