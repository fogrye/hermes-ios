import HermesMarkdown
import SwiftUI

/// The source of a page, highlighted, in a sheet: scrolls both ways, with Copy.
struct CanvasSourceSheet: View {
    let source: String
    let kind: HTMLSandbox.Kind
    let style: MarkdownStyle
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView([.vertical, .horizontal]) {
                HighlightedCodeText(code: source, language: kind.rawValue, style: style).equatable()
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle(kind.rawValue.uppercased())
            .navigationBarTitleDisplayModeInline()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .cancellationAction) {
                    Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        CodeBlockView.copyToPasteboard(source)
                        copied = true
                    }
                }
            }
        }
        .presentationDetents([.large])
    }
}

extension View {
    func navigationBarTitleDisplayModeInline() -> some View {
        #if canImport(UIKit)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}

/// The network switch of a page: a menu with one toggle and what it means. Reads and writes `CanvasNetworkState`, so it is
/// the switch of the page wherever the page is shown.
struct CanvasNetworkMenu<Label: View>: View {
    let key: String
    @ViewBuilder let label: Label

    var body: some View {
        Menu {
            Section("Lets this page load images, scripts, fonts, videos and frames from the internet, and send requests.") {
                Toggle(isOn: CanvasNetworkState.shared.binding(for: key)) {
                    SwiftUI.Label("Allow Network Access", systemImage: "network")
                }
            }
        } label: {
            label
        }
        .accessibilityLabel("Network access")
        .accessibilityValue(CanvasNetworkState.shared.allows(key) ? "On" : "Off")
    }
}
