// swift-tools-version: 6.2
import PackageDescription

// HermesMarkdown: block-level Markdown parser + code tokenizer (Foundation only).
// HermesMarkdownUI: SwiftUI rendering of the parsed blocks.
let package = Package(
    name: "HermesMarkdown",
    // HermesMarkdownUI shows text (Open, Copy Source, Done, ...): its strings live in Resources/Localizable.xcstrings.
    defaultLocalization: "en",
    platforms: [.iOS(.v26), .macOS(.v26), .watchOS(.v26)],
    products: [
        .library(name: "HermesMarkdown", targets: ["HermesMarkdown"]),
        .library(name: "HermesMarkdownUI", targets: ["HermesMarkdownUI"]),
    ],
    targets: [
        .target(name: "HermesMarkdown"),
        .target(
            name: "HermesMarkdownUI",
            dependencies: ["HermesMarkdown"],
            // Bundled KaTeX (MIT) and the page that renders one formula: no network is ever involved. The string
            // catalog is processed (compiled) like any localized resource.
            resources: [.copy("Resources/KaTeX"), .process("Resources/Localizable.xcstrings")]
        ),
        .testTarget(name: "HermesMarkdownTests", dependencies: ["HermesMarkdown", "HermesMarkdownUI"]),
    ],
    swiftLanguageModes: [.v6]
)
