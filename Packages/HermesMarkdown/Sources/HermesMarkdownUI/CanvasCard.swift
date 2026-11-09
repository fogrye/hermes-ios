import HermesMarkdown
import SwiftUI

/// An html or svg block of a reply, presented the way a canvas is: a card with the page's name, a modest live view of the
/// page and an Open button. The page runs right there (nothing to tap to see it) and a tap anywhere on it opens the
/// full-screen canvas viewer. The card is a fixed size, so the page loading, the network switch and the stand-in being
/// replaced by the page move nothing around it.
///
/// While the reply still streams, its last block may be an open fence: `isWriting` shows the tail of the code in the same
/// box, and the page replaces it once the reply settles.
struct CanvasCard: View {
    let source: String
    let kind: HTMLSandbox.Kind
    let style: MarkdownStyle
    var isWriting = false

    /// The height of the page area; the card is this and its header tall.
    static let pageHeight: CGFloat = 200
    /// The header's height at the default text size.
    static let baseHeaderHeight: CGFloat = 52
    static let baseHeight: CGFloat = pageHeight + baseHeaderHeight

    @Environment(\.markdownIsStreaming) private var isStreaming
    @Environment(\.canvasResolver) private var resolver
    @ScaledMetric(relativeTo: .subheadline) private var headerHeight = Self.baseHeaderHeight
    @State private var shown: String?
    @State private var viewingSource = false
    @State private var opening = false
    @State private var presented: CanvasDocument?
    #if canImport(UIKit)
    @State private var controller = CanvasWebController()
    #endif

    private var title: String {
        if let title = HTMLSandbox.title(of: source, kind: kind) { return title }
        guard isWriting else { return HTMLSandbox.fallbackTitle(for: kind) }
        return kind == .svg ? "Drawing…" : "Writing page…"
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            pageArea
                .frame(height: Self.pageHeight)
                .frame(maxWidth: .infinity)
                .background(isWriting ? Color.clear : Color.white)
                .clipped()
                .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 0.5) }
        }
        .frame(maxWidth: .infinity)
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5) }
        .accessibilityElement(children: .contain)
        .task(id: source) {
            guard !isWriting else { return }
            // While the text still streams the page reloads only after the source has stayed unchanged for a moment.
            if isStreaming, shown != nil { try? await Task.sleep(for: .milliseconds(400)) }
            guard !Task.isCancelled else { return }
            shown = source
        }
        .sheet(isPresented: $viewingSource) { CanvasSourceSheet(source: source, kind: kind, style: style) }
        #if canImport(UIKit)
        .fullScreenCover(item: $presented) { document in
            CanvasViewer(document: document, initialIndex: document.index(ofSource: source))
        }
        #endif
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: kind == .svg ? "scribble.variable" : "safari")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.tint)
                .frame(width: 30, height: 30)
                .background(.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(kind == .svg ? "SVG drawing" : "HTML page")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Same slots in the stand-in, hidden: the title never gets a different width when the page takes over.
            Button(action: open) {
                Text("Open")
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.tint.opacity(0.14), in: .capsule)
            }
            .buttonStyle(.plain)
            .opacity(isWriting ? 0 : 1)
            .allowsHitTesting(!isWriting)
            .accessibilityHidden(isWriting)
            .accessibilityLabel("Open \(title)")
            optionsMenu
                .opacity(isWriting ? 0 : 1)
                .allowsHitTesting(!isWriting)
                .accessibilityHidden(isWriting)
        }
        .padding(.horizontal, 12)
        .frame(height: headerHeight)
    }

    private var optionsMenu: some View {
        let key = HTMLNetworkChoices.pageKey(kind: kind, source: source)
        let network = CanvasNetworkState.shared
        return Menu {
            Button("Open", systemImage: "arrow.up.left.and.arrow.down.right", action: open)
            Button("View Source", systemImage: "chevron.left.forwardslash.chevron.right") { viewingSource = true }
            Button("Copy Source", systemImage: "doc.on.doc") { CodeBlockView.copyToPasteboard(source) }
            Section("Lets this page load images, scripts, fonts, videos and frames from the internet, and send requests.") {
                Toggle(isOn: network.binding(for: key)) {
                    Label(
                        network.allows(key) ? "Network On" : "Network Off",
                        systemImage: network.allows(key) ? "network" : "network.slash"
                    )
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Page options")
    }

    // MARK: Page

    @ViewBuilder private var pageArea: some View {
        if isWriting {
            writing
        } else {
            #if canImport(UIKit)
            CanvasPageView(source: shown ?? source, kind: kind, controller: controller, interactive: false)
                .overlay { Color.clear.contentShape(Rectangle()).onTapGesture(perform: open) }
                .accessibilityLabel(kind == .svg ? "SVG preview" : "HTML preview")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(named: "Open", open)
            #else
            Text("Preview is available on iOS.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            #endif
        }
    }

    /// What stands in for the page while its fence is still open: the tail of the code as it arrives.
    private var writing: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            Text(Self.tail(of: source))
                .font(style.codeFont)
                .foregroundStyle(.secondary)
                .lineLimit(10)
                .truncationMode(.head)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                Image(systemName: kind == .svg ? "scribble.variable" : "safari")
                Text(kind == .svg ? "Drawing SVG…" : "Writing page…")
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.tertiary)
            .padding(12)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(kind == .svg ? "SVG, still being written" : "HTML page, still being written")
    }

    /// The last lines of `source`, each cut to a screen's worth, so a long page never lays out all its text.
    static func tail(of source: String, lines: Int = 10, width: Int = 120) -> String {
        source.suffix(lines * width).split(separator: "\n", omittingEmptySubsequences: false)
            .suffix(lines).map { String($0.prefix(width)) }.joined(separator: "\n")
    }

    // MARK: Opening

    /// Opens the viewer on the canvas this page is a version of. The chat knows the other versions; asking takes a moment on a
    /// long chat the first time, so the viewer appears complete (its version switcher included) rather than changing under
    /// the reader.
    private func open() {
        #if canImport(UIKit)
        guard !opening, presented == nil else { return }
        opening = true
        let kind = kind
        let source = source
        let resolver = resolver
        Task {
            let found = await resolver?.canvas(kind: kind, source: source)
            presented = found ?? .single(kind: kind, source: source)
            opening = false
        }
        #endif
    }
}
