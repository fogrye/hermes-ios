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
    /// The page is a widget a reply draws in place (`::preview`), in the card or opened full screen: it gets the theme Hermes
    /// Desktop hands such a page (`HTMLSandbox.widgetDocument`), follows the app's appearance and sits on the system
    /// background, so the viewer looks like the card, bigger.
    var themed = false

    /// The document the web view loads: the card and the viewer both come through here.
    static func html(source: String, kind: HTMLSandbox.Kind, themed: Bool) -> String {
        themed ? HTMLSandbox.widgetDocument(source: source, kind: kind) : HTMLSandbox.document(source: source, kind: kind)
    }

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
                html: Self.html(source: source, kind: kind, themed: themed),
                allowsNetwork: allows,
                interactive: interactive, themed: themed, openLink: { open($0) },
                onBlocked: { count in withAnimation(.easeOut(duration: 0.2)) { setBlocked.wrappedValue = count } }
            )
            .background(themed ? Color(uiColor: .systemBackground) : Color.white)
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

/// Set by the file viewer when the file it shows is a `::preview` page of a reply: the page is themed as the card is.
public extension EnvironmentValues {
    @Entry var themesHTMLPage = false
}

/// A page that fills the space it is given, for places that show a page without the canvas viewer (an html file of the
/// chat's folder in the Artifacts list): the same web view, key and notice as everywhere, no box of its own height.
/// `cover` is drawn over the page from the first frame until the web view has loaded it, so the page is never a blank white
/// box while WebKit starts; it goes away in place (a fade, no change of layout).
public struct CanvasPageFill: View {
    private let source: String
    private let kind: HTMLSandbox.Kind
    private let cover: AnyView?
    @State private var controller = CanvasWebController()
    @State private var readiness = PageReadiness()
    @Environment(\.themesHTMLPage) private var themed

    public init(source: String, kind: HTMLSandbox.Kind) {
        self.source = source
        self.kind = kind
        cover = nil
    }

    public init(source: String, kind: HTMLSandbox.Kind, cover: some View) {
        self.source = source
        self.kind = kind
        self.cover = AnyView(cover)
    }

    public var body: some View {
        CanvasPageView(source: source, kind: kind, controller: controller, interactive: true, underneath: .bottom, themed: themed)
            .accessibilityLabel(kind == .svg ? "SVG page" : "HTML page")
            .overlay {
                if let cover, !readiness.isLoaded {
                    cover
                        .transition(.opacity)
                }
            }
            .animation(.smooth(duration: 0.2), value: readiness.isLoaded)
            .onAppear {
                guard cover != nil else { return }
                let readiness = readiness
                controller.onFinished = { readiness.isLoaded = true }
            }
    }
}

/// Whether the web view has finished its first load. Holds nothing of the view or the controller.
@MainActor
@Observable
private final class PageReadiness {
    var isLoaded = false
}
#endif
