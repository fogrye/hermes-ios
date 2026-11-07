import Foundation
import HermesCore
import Observation

/// One file's detail screen: its text (Markdown rendered, source highlighted, anything else plain), or the card of a file
/// that has nothing to show here. Pictures, PDFs and Office files never come here: they go straight to Quick Look.
@MainActor
@Observable
final class FilePreviewModel {
    enum Content {
        case loading
        case document(FileDocument)
        /// Not text (the server found NUL bytes, or the type is known to be binary): download and share only.
        case binary
        case failed(String)
    }

    let entry: FileEntry
    let kind: FileKind
    private(set) var content: Content
    /// Markdown is shown as source instead of rendered.
    private(set) var showsSource = false

    @ObservationIgnored private let service: any FilesServicing
    @ObservationIgnored private let profile: String?
    @ObservationIgnored private var text: FileText?

    init(entry: FileEntry, service: any FilesServicing, profile: String?) {
        self.entry = entry
        self.service = service
        self.profile = profile
        kind = entry.kind
        content = entry.kind.preview == .text ? .loading : .binary
    }

    var isMarkdown: Bool { kind == .markdown }

    var document: FileDocument? {
        if case let .document(document) = content { return document }
        return nil
    }

    func load() async {
        guard kind.preview == .text else { return }
        if case .document = content { return }
        content = .loading
        do {
            let loaded = try await service.readText(path: entry.path, profile: profile)
            text = loaded
            if loaded.isBinary {
                content = .binary
                return
            }
            content = .document(await Self.document(for: entry, kind: kind, text: loaded, asSource: showsSource))
        } catch is CancellationError {
            return
        } catch {
            content = .failed(FilesErrorText.describe(error))
        }
    }

    /// Markdown: rendered or as source.
    func setShowsSource(_ shows: Bool) async {
        guard shows != showsSource, let text, isMarkdown else { return }
        showsSource = shows
        content = .document(await Self.document(for: entry, kind: kind, text: text, asSource: shows))
    }

    private static func document(for entry: FileEntry, kind: FileKind, text: FileText, asSource: Bool) async -> FileDocument {
        await Task.detached(priority: .userInitiated) {
            FileDocument.make(
                name: entry.name, kind: kind, text: text.text, isTruncated: text.isTruncated, byteSize: text.byteSize, asSource: asSource
            )
        }.value
    }
}
