#if canImport(UIKit)
import CoreTransferable
import HermesMarkdown
import SwiftUI
import UniformTypeIdentifiers

/// A canvas, full screen: the page edge to edge under a minimal toolbar. Its title and, when the chat revised the page
/// across turns, a version switcher (‹ Version 2 of 3 ›); Reload, the network switch, and a menu with View Source, Copy
/// Source and Share (the page as an `.html` / `.svg` file, or rendered as a PDF); Done. The page is the same page as the card
/// in the reply or the Artifacts list that opened it, under the same network choice: the key is the page's own.
public struct CanvasViewer<Extras: View>: View {
    private let document: CanvasDocument
    private let extras: (CanvasVersion) -> Extras

    @Environment(\.dismiss) private var dismiss
    @State private var index: Int
    @State private var controller = CanvasWebController()
    @State private var viewingSource = false

    /// - Parameters:
    ///   - initialIndex: the version to open on (clamped), the newest by default.
    ///   - extras: more items for the "…" menu, for the version on screen (the host's own actions, "Show in Chat").
    public init(
        document: CanvasDocument,
        initialIndex: Int? = nil,
        @ViewBuilder extras: @escaping (CanvasVersion) -> Extras
    ) {
        self.document = document
        self.extras = extras
        _index = State(initialValue: min(max(initialIndex ?? document.versions.count - 1, 0), document.versions.count - 1))
    }

    private var version: CanvasVersion { document.versions[index] }
    private var kind: HTMLSandbox.Kind { document.kind }
    private var key: String { version.key(kind: kind) }
    private var title: String { HTMLSandbox.title(of: version.source, kind: kind) ?? document.title }

    public var body: some View {
        NavigationStack {
            CanvasPageView(source: version.source, kind: kind, controller: controller, interactive: true, underneath: .all)
                .navigationTitle(title)
                .navigationSubtitle(subtitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
                // The page is always light, so the bars over it are too: white labels on a white page cannot be read.
                .toolbarColorScheme(.light, for: .navigationBar)
                .toolbarColorScheme(.light, for: .bottomBar)
                .sheet(isPresented: $viewingSource) { CanvasSourceSheet(source: version.source, kind: kind, style: .message) }
        }
        .accessibilityIdentifier("canvas.viewer")
    }

    private var subtitle: String {
        document.versions.count > 1 ? "Version \(index + 1) of \(document.versions.count)" : (kind == .svg ? "SVG drawing" : "HTML page")
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Done") { dismiss() }
                .accessibilityIdentifier("canvas.done")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            CanvasNetworkMenu(key: key) {
                Image(systemName: CanvasNetworkState.shared.allows(key) ? "network" : "network.slash")
            }
            .accessibilityIdentifier("canvas.network")
            Button("Reload", systemImage: "arrow.clockwise") { controller.reload() }
                .accessibilityIdentifier("canvas.reload")
            Menu {
                Button("View Source", systemImage: "chevron.left.forwardslash.chevron.right") { viewingSource = true }
                Button("Copy Source", systemImage: "doc.on.doc") { CodeBlockView.copyToPasteboard(version.source) }
                Divider()
                shareItems
                let more = extras(version)
                if Extras.self != EmptyView.self {
                    Divider()
                    more
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("Canvas options")
            .accessibilityIdentifier("canvas.menu")
        }
        if document.versions.count > 1 {
            ToolbarItemGroup(placement: .bottomBar) { versionSwitcher }
        }
    }

    @ViewBuilder private var shareItems: some View {
        let name = CanvasExport.fileName(title: title)
        if kind == .svg {
            ShareLink(item: CanvasSVGFile(name: name, source: version.source), preview: SharePreview("\(name).svg")) {
                Label("Share SVG File", systemImage: "doc")
            }
        } else {
            ShareLink(
                item: CanvasHTMLFile(name: name, document: HTMLSandbox.document(source: version.source, kind: kind)),
                preview: SharePreview("\(name).html")
            ) {
                Label("Share HTML File", systemImage: "doc")
            }
        }
        ShareLink(item: CanvasPDF(controller: controller), preview: SharePreview("\(name).pdf")) {
            Label("Share as PDF", systemImage: "doc.richtext")
        }
    }

    @ViewBuilder private var versionSwitcher: some View {
        Button("Previous Version", systemImage: "chevron.left") { select(index - 1) }
            .disabled(index == 0)
            .accessibilityIdentifier("canvas.previous")
        Spacer()
        Menu {
            ForEach(Array(document.versions.enumerated().reversed()), id: \.element.id) { offset, item in
                Button {
                    select(offset)
                } label: {
                    Text("Version \(offset + 1)" + (item.date.map { " · " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""))
                }
            }
        } label: {
            Text("Version \(index + 1) of \(document.versions.count)").font(.subheadline.weight(.medium))
        }
        .accessibilityIdentifier("canvas.versions")
        Spacer()
        Button("Next Version", systemImage: "chevron.right") { select(index + 1) }
            .disabled(index >= document.versions.count - 1)
            .accessibilityIdentifier("canvas.next")
    }

    /// Shows another version. A version the reader never chose a network setting for takes the one the reader had on the
    /// version they came from (when that was a choice, not the default), so a revised page does not fall back offline.
    private func select(_ new: Int) {
        guard document.versions.indices.contains(new), new != index else { return }
        let network = CanvasNetworkState.shared
        let newKey = document.versions[new].key(kind: kind)
        if network.hasChoice(key), !network.hasChoice(newKey) { network.set(network.allows(key), for: newKey) }
        index = new
    }
}

public extension CanvasViewer where Extras == EmptyView {
    init(document: CanvasDocument, initialIndex: Int? = nil) {
        self.init(document: document, initialIndex: initialIndex) { _ in EmptyView() }
    }
}

// MARK: - Sharing

/// What the share sheet is given: a file with the page's name, written when the sheet asks for it.
enum CanvasExport {
    /// A name safe as a file name: the title without path separators and control characters, at most 60 characters.
    static func fileName(title: String) -> String {
        let cleaned = title.unicodeScalars.map { scalar -> Character in
            "/\\:*?\"<>|".unicodeScalars.contains(scalar) || CharacterSet.controlCharacters.contains(scalar) ? "-" : Character(scalar)
        }
        let name = String(cleaned).trimmingCharacters(in: .whitespaces).prefix(60)
        return name.isEmpty ? "Page" : String(name)
    }

    static func write(_ text: String, name: String, ext: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("CanvasShare", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(name).\(ext)")
        try Data(text.utf8).write(to: url, options: .atomic)
        return url
    }
}

private struct CanvasHTMLFile: Transferable {
    let name: String
    let document: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .html) { item in
            SentTransferredFile(try CanvasExport.write(item.document, name: item.name, ext: "html"))
        }
    }
}

private struct CanvasSVGFile: Transferable {
    let name: String
    let source: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .svg) { item in
            SentTransferredFile(try CanvasExport.write(item.source, name: item.name, ext: "svg"))
        }
    }
}

/// The page rendered by the web view as it is now, the whole page in one PDF page.
private struct CanvasPDF: Transferable {
    let controller: CanvasWebController

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .pdf) { item in try await item.controller.pdf() }
    }
}
#endif
