import HermesMarkdown
import SwiftUI

/// An html or svg block of a reply, presented the way a canvas is: a card with the page's name, a modest live view of the
/// page and an Open button. The page runs right there (nothing to tap to see it) and a tap anywhere on it opens the
/// full-screen canvas viewer. The card is a fixed size, so the page loading, the network switch and the stand-in being
/// replaced by the page move nothing around it.
///
/// While the reply still streams, its last block may be an open fence: `isWriting` shows the tail of the code in the same
/// box, and the page replaces it once the reply settles.
///
/// A card can also show a page that lives in a file on the host (`::preview{file="…"}`, see `PreviewPageCard`): `hosted` names
/// the file, says what is known of its text (not yet, loading, here, unavailable) and what Open does. The box is the same size
/// in every phase and the page replaces the stand-in in place.
struct CanvasCard: View {
    let source: String
    let kind: HTMLSandbox.Kind
    let style: MarkdownStyle
    var isWriting = false
    var hosted: HostedPage?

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
    @State private var facts = PageFacts()
    #if canImport(UIKit)
    @State private var controller = CanvasWebController()
    #endif

    init(source: String, kind: HTMLSandbox.Kind, style: MarkdownStyle, isWriting: Bool = false) {
        self.source = source
        self.kind = kind
        self.style = style
        self.isWriting = isWriting
    }

    /// A card for a page in a file of the host; `page.height` is the page area's height.
    init(hosted page: HostedPage, style: MarkdownStyle) {
        if case let .page(text) = page.phase { source = text } else { source = "" }
        kind = .html
        self.style = style
        hosted = page
    }

    /// The page area's height.
    private var boxHeight: CGFloat { hosted?.height ?? Self.pageHeight }

    /// There is no page to run in the box: its fence is open, or the text of the host's file is not here.
    private var hasNoPage: Bool { isWriting || (hosted != nil && hosted?.page == nil) }

    #if canImport(UIKit)
    /// A card that shows its page in `controller`, which the caller keeps a handle to (the tests watch it go).
    init(source: String, kind: HTMLSandbox.Kind, style: MarkdownStyle, isWriting: Bool = false, controller: CanvasWebController) {
        self.init(source: source, kind: kind, style: style, isWriting: isWriting)
        _controller = State(initialValue: controller)
    }
    #endif

    private var title: String {
        if let hosted {
            guard hosted.page != nil else { return hosted.fileName }
            return facts.title(of: source, kind: kind, writing: false) ?? hosted.fileName
        }
        if let title = facts.title(of: source, kind: kind, writing: isWriting) { return title }
        guard isWriting else { return HTMLSandbox.fallbackTitle(for: kind) }
        return kind == .svg ? "Drawing…" : "Writing page…"
    }

    private var subtitle: String {
        guard let hosted else { return kind == .svg ? "SVG drawing" : "HTML page" }
        return title == hosted.fileName ? "HTML page" : "HTML page · \(hosted.fileName)"
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            pageArea
                .frame(height: boxHeight)
                .frame(maxWidth: .infinity)
                .background(hasNoPage ? Color.clear : pageBackground)
                .clipped()
                .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 0.5) }
        }
        .frame(maxWidth: .infinity)
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5) }
        .accessibilityElement(children: .contain)
        .task(id: source) {
            guard !hasNoPage else { return }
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

    /// What the page sits on: white for a page of a reply (it is shown in light), the system background for a hosted widget
    /// page, which follows the appearance like the viewer that opens it.
    private var pageBackground: Color {
        #if canImport(UIKit)
        hosted != nil ? Color(uiColor: .systemBackground) : Color.white
        #else
        Color.white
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
                Text(subtitle)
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

    /// The page's options. While the page is still being written the slot is empty (the box stays the same size): the menu
    /// is hidden then, and building it would hash the whole text on every delta.
    @ViewBuilder private var optionsMenu: some View {
        if hasNoPage {
            Color.clear.frame(width: 32, height: 44)
        } else {
            let key = facts.key(kind: kind, source: source)
            let network = CanvasNetworkState.shared
            Menu {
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
    }

    // MARK: Page

    @ViewBuilder private var pageArea: some View {
        if isWriting {
            writing
        } else if let hosted, hosted.page == nil {
            hostedStandIn(hosted)
        } else {
            #if canImport(UIKit)
            CanvasPageView(source: shown ?? source, kind: kind, controller: controller, interactive: false, themed: hosted != nil)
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

    /// What stands in for a host file's page until its text is here, in the same box.
    private func hostedStandIn(_ page: HostedPage) -> some View {
        VStack(spacing: 8) {
            switch page.phase {
            case .waiting:
                Image(systemName: "safari")
                Text("Waiting for the reply to finish…")
            case .loading, .page:
                ProgressView()
                Text("Loading page…")
            case .unavailable(let message):
                Image(systemName: "exclamationmark.triangle")
                Text(message).lineLimit(3)
            }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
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
        if let hosted {
            hosted.open()
            return
        }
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

/// What a card works out from its page's text, once per text: the name (a scan of the start of the page) and the network
/// key (a hash of all of it). A card is redrawn for every delta while its page is written and by every network change, and
/// neither may cost a pass over the text each time. A plain object the card keeps in `@State` and never reads for display
/// changes, so filling it in a `body` redraws nothing.
@MainActor
final class PageFacts {
    private var titledSource: String?
    private var titleValue: String?
    private var keyedSource: String?
    private var keyValue = ""
    private(set) var titleScans = 0
    private(set) var keyHashes = 0

    /// The page's name. While the page is being written a name once found stays: it is not looked for again on every
    /// delta, and the settled page is scanned once more for its exact name.
    func title(of source: String, kind: HTMLSandbox.Kind, writing: Bool) -> String? {
        if titledSource == source { return titleValue }
        if writing, titleValue != nil { return titleValue }
        titleScans += 1
        titleValue = HTMLSandbox.title(of: source, kind: kind)
        titledSource = source
        return titleValue
    }

    func key(kind: HTMLSandbox.Kind, source: String) -> String {
        if keyedSource == source { return keyValue }
        keyHashes += 1
        keyValue = HTMLNetworkChoices.pageKey(kind: kind, source: source)
        keyedSource = source
        return keyValue
    }
}
