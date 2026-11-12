#if canImport(UIKit)
import HermesMarkdown
import SwiftUI

/// A page as it runs: the sandboxed web view with its "External content blocked · Allow" notice, an overlay, so showing or
/// hiding it moves nothing. The network choice is read from `CanvasNetworkState` under the page's key and written back to
/// it, so this page is the same wherever it is shown. The owner keeps the controller (to reload the page, to make a PDF).
struct CanvasPageView: View {
    let source: String
    let kind: HTMLSandbox.Kind
    let controller: CanvasWebController
    /// The page scrolls and takes touches (the viewer); otherwise it is a picture of the page.
    let interactive: Bool
    /// The edges the page runs under (the bars of the viewer): its start and end are padded clear of them by the web view,
    /// and the notice stays inside the safe area.
    var underneath: Edge.Set = []
    /// The page is a widget a reply draws in place (`::preview`): it gets the theme Hermes Desktop hands such a page
    /// (`HTMLSandbox.widgetDocument`).
    var themed = false

    @Environment(\.openURL) private var openURL
    @State private var blocked = 0

    private var key: String { HTMLNetworkChoices.pageKey(kind: kind, source: source) }

    var body: some View {
        let network = CanvasNetworkState.shared
        let key = key
        let allows = network.allows(key)
        // The controller keeps these closures, so they hold the environment value and a binding, never this view (which
        // holds the controller).
        let open = openURL
        let setBlocked = $blocked
        ZStack(alignment: .bottom) {
            CanvasWebView(
                controller: controller,
                html: themed ? HTMLSandbox.widgetDocument(source: source, kind: kind) : HTMLSandbox.document(source: source, kind: kind),
                allowsNetwork: allows,
                interactive: interactive, openLink: { open($0) },
                onBlocked: { count in withAnimation(.easeOut(duration: 0.2)) { setBlocked.wrappedValue = count } }
            )
            .background(Color.white)
            .ignoresSafeArea(edges: underneath)
            if blocked > 0, !allows {
                Button { network.set(true, for: key) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "network.slash")
                        Text("External content blocked")
                        Text("·").foregroundStyle(.secondary)
                        Text("Allow").fontWeight(.semibold).foregroundStyle(.tint)
                    }
                    .font(.footnote)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(.regularMaterial, in: .capsule)
                    .overlay(Capsule().strokeBorder(.separator, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .padding(.bottom, 10)
                .transition(.opacity)
                .accessibilityLabel("External content blocked")
                .accessibilityHint("Allows this page to use the network")
            }
        }
        .onChange(of: allows) { blocked = 0 }
    }
}

/// A page that fills the space it is given, for places that show a page without the canvas viewer (an html file of the
/// chat's folder in the Artifacts list): the same web view, key and notice as everywhere, no box of its own height.
public struct CanvasPageFill: View {
    private let source: String
    private let kind: HTMLSandbox.Kind
    @State private var controller = CanvasWebController()

    public init(source: String, kind: HTMLSandbox.Kind) {
        self.source = source
        self.kind = kind
    }

    public var body: some View {
        CanvasPageView(source: source, kind: kind, controller: controller, interactive: true, underneath: .bottom)
            .accessibilityLabel(kind == .svg ? "SVG page" : "HTML page")
    }
}
#endif
