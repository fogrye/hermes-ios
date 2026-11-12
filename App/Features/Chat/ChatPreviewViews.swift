import HermesChat
import HermesCore
import HermesMarkdown
import HermesMarkdownUI
import SwiftUI

/// What a `::preview{file="…"}` of a reply is drawn as, decided from the value and the chat's folder. Pure: tested in
/// `PreviewPlanTests`.
///
/// Hermes Desktop (`inline-preview-directive.tsx`): an HTML file of the chat's folder is a live page in the reply; every other
/// target (a file that is not HTML, an address) is its preview card, which opens the target in the preview pane. Here the card
/// is the chat's file chip (it opens the file viewer every file of the chat opens), and an address opens in the app's
/// browser.
nonisolated enum PreviewPlan: Equatable {
    /// An HTML file. `path` is where it is on the host, `nil` when `raw` is relative and the chat has no folder (yet).
    case page(raw: String, path: String?)
    /// An address: Desktop only offers it as a card (its own pane opens it, through an SSH tunnel to a remote host's
    /// `localhost`, which a phone has no equivalent of).
    case web(URL)
    /// Any other file or folder.
    case file(raw: String, isFolder: Bool)

    static func make(file: String, folder: String?) -> Self? {
        guard let target = PreviewDirective.target(of: file) else { return nil }
        switch target {
        case .web(let url): return .web(url)
        case .page(let path): return .page(raw: path, path: ArtifactDerivation.resolvedPath(path, cwd: folder))
        case .file(let path): return .file(raw: path, isFolder: path.hasSuffix("/"))
        }
    }

    /// An address on the host's own machine: from this phone it names the phone, not the host.
    nonisolated static func isLoopback(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "localhost" || host == "0.0.0.0" || host == "::1" || host.hasPrefix("127.")
    }
}

/// The HTML text of recently read preview files, so a card that scrolls out of the transcript and back (its cell is reused)
/// shows its page at once instead of reading the file again. A page the agent rewrites shows its new text after a minute (a
/// later message that names the file is read afresh).
@MainActor
enum PreviewPageCache {
    private static let lifetime: TimeInterval = 60
    private static let limit = 16
    private static var entries: [String: (date: Date, text: String)] = [:]

    static func text(profile: String?, path: String, now: Date = Date()) -> String? {
        guard let entry = entries[key(profile, path)], now.timeIntervalSince(entry.date) < lifetime else { return nil }
        return entry.text
    }

    static func store(_ text: String, profile: String?, path: String, now: Date = Date()) {
        if entries.count >= limit {
            entries = entries.filter { now.timeIntervalSince($0.value.date) < lifetime }
            if entries.count >= limit, let oldest = entries.min(by: { $0.value.date < $1.value.date })?.key {
                entries[oldest] = nil
            }
        }
        entries[key(profile, path)] = (now, text)
    }

    private static func key(_ profile: String?, _ path: String) -> String { "\(profile ?? "")|\(path)" }
}

/// One `::preview` of a reply. The shape decided by `PreviewPlan`; every shape is a fixed size.
struct PreviewDirectiveView: View {
    let file: String
    let pageHeight: CGFloat
    let isStreaming: Bool
    let dashboard: any DashboardServicing
    let profile: String?
    /// The chat's picture loader (a picture file is drawn as the picture).
    var images: MediaImageLoader?

    @Environment(\.chatFiles) private var chatFiles
    @Environment(\.markdownFiles) private var files

    var body: some View {
        switch PreviewPlan.make(file: file, folder: chatFiles?.folder) {
        case let .page(raw, path)?:
            PreviewPageView(
                raw: raw, path: path, pageHeight: pageHeight, isStreaming: isStreaming, dashboard: dashboard, profile: profile
            )
        case let .web(url)?:
            PreviewLinkCard(url: url)
        case let .file(raw, isFolder)?:
            if !isFolder, let images, let absolute = DeliveredPicture.hostPath(raw, folder: chatFiles?.folder) {
                DeliveredPicture(path: absolute, images: images) { chatFiles?.openMedia(raw, files?.source) }
            } else {
                let name = FilePaths.name(of: raw)
                FileAttachmentChip(attachment: MessageAttachment(kind: .file, path: raw, name: name.isEmpty ? raw : name)) {
                    if isFolder, let path = ArtifactDerivation.resolvedPath(raw, cwd: chatFiles?.folder) {
                        chatFiles?.open(MarkdownFileTarget(path: path, isFolder: true), files?.source)
                    } else {
                        chatFiles?.openMedia(raw, files?.source)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        case nil:
            EmptyView()
        }
    }
}

/// An HTML file of the host shown live in the reply: the canvas card of an `html` block, its page read from the host once the
/// reply has settled (Desktop reads it then: mid-stream the file is often mid-write). The card is one size in every phase, so
/// the page, a failure or a cached copy replace the stand-in in place; Open and a tap on the page open the file viewer.
private struct PreviewPageView: View {
    let raw: String
    let path: String?
    let pageHeight: CGFloat
    let isStreaming: Bool
    let dashboard: any DashboardServicing
    let profile: String?

    @Environment(\.chatFiles) private var chatFiles
    @Environment(\.markdownFiles) private var files
    @State private var phase: HostedPage.Phase

    init(raw: String, path: String?, pageHeight: CGFloat, isStreaming: Bool, dashboard: any DashboardServicing, profile: String?) {
        self.raw = raw
        self.path = path
        self.pageHeight = pageHeight
        self.isStreaming = isStreaming
        self.dashboard = dashboard
        self.profile = profile
        // A copy read a moment ago is on screen in the first frame.
        _phase = State(initialValue: Self.firstPhase(path: path, isStreaming: isStreaming, profile: profile))
    }

    var body: some View {
        PreviewPageCard(page: HostedPage(
            fileName: FilePaths.name(of: raw), phase: phase, height: pageHeight, open: { [chatFiles, files] in
                chatFiles?.openPreview(raw, files?.source)
            }
        ))
        .accessibilityIdentifier("chat.preview.page")
        .task(id: LoadKey(path: path, isStreaming: isStreaming)) { await load() }
    }

    private struct LoadKey: Equatable {
        let path: String?
        let isStreaming: Bool
    }

    private static func firstPhase(path: String?, isStreaming: Bool, profile: String?) -> HostedPage.Phase {
        guard let path else { return .unavailable(Self.noFolder) }
        if let text = PreviewPageCache.text(profile: profile, path: path), !isStreaming { return .page(text) }
        return isStreaming ? .waiting : .loading
    }

    private static let noFolder = "This chat has no folder to look for the file in."

    private func load() async {
        guard let path else {
            phase = .unavailable(Self.noFolder)
            return
        }
        if isStreaming {
            if case .page = phase { return }
            phase = .waiting
            return
        }
        if let text = PreviewPageCache.text(profile: profile, path: path) {
            phase = .page(text)
            return
        }
        if case .page = phase {} else { phase = .loading }
        guard let service = dashboard as? any FilesServicing else {
            phase = .unavailable("This server doesn't let the app read files.")
            return
        }
        do {
            let loaded = try await service.readText(path: path, profile: profile)
            guard !Task.isCancelled else { return }
            if loaded.isBinary || loaded.text.isEmpty {
                phase = .unavailable("\(FilePaths.name(of: path)) isn't a page.")
            } else if loaded.isTruncated {
                phase = .unavailable("This page is too large to show here. Tap Open to see the file.")
            } else {
                PreviewPageCache.store(loaded.text, profile: profile, path: path)
                phase = .page(loaded.text)
            }
        } catch is CancellationError {
            return
        } catch {
            phase = .unavailable(FilesErrorText.describe(error))
        }
    }
}

/// A `::preview` that names an address. Desktop shows the preview card and opens the address in its pane; here a card of the
/// same size as a file chip opens it in the app's browser (a tap, so the link gate of web pages is not in play).
private struct PreviewLinkCard: View {
    let url: URL

    @Environment(\.openURL) private var openURL

    private var detail: String {
        PreviewPlan.isLoopback(url) ? "Web preview · on the Hermes host" : "Web preview · tap to open"
    }

    var body: some View {
        Button { openURL(url) } label: {
            HStack(spacing: 10) {
                Image(systemName: "safari")
                    .font(.title3)
                    .frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 0) {
                    Text(url.host.map { $0 + (url.port.map { ":\($0)" } ?? "") } ?? url.absoluteString)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: 220, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel("Web preview \(url.absoluteString)")
        .accessibilityHint("Opens the address")
        .accessibilityAddTraits(.isLink)
        .accessibilityIdentifier("chat.preview.link")
    }
}
