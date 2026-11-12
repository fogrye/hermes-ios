import HermesChat
import HermesCore
import SwiftUI

/// A CSV or TSV file on the host as a table. A file of up to 8 MiB is downloaded whole (the host's text preview stops at
/// 512 KiB, which is a few thousand rows), read from disk and parsed off the main actor; a bigger one shows what the preview
/// has, with a note. Either way the grid appears once, final, when the parse is done.
struct ArtifactHostTable: View {
    let entry: FileEntry
    let store: FilesStore
    let profile: String?
    let hint: DelimitedText.Delimiter
    let artifact: Artifact
    let operations: ArtifactOperations
    let state: ArtifactFileState?

    @State private var phase: Phase = .loading
    @State private var attempt = 0

    private enum Phase {
        case loading
        case table(DelimitedTable, CSVTableCut?)
        case failed(String)
    }

    /// Larger files are not fetched whole just to look at the start of them.
    static let downloadLimit: Int64 = 8 * 1024 * 1024

    var body: some View {
        Group {
            switch phase {
            case .loading:
                VStack(spacing: Theme.Spacing.m) {
                    if let fraction = store.downloads[entry.path]?.progress?.fraction {
                        ProgressView(value: fraction).frame(maxWidth: 220)
                    } else {
                        ProgressView()
                    }
                    if store.downloads[entry.path] != nil {
                        Button("Cancel", role: .cancel) { store.cancelDownload(entry.path) }
                            .font(.footnote)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .table(table, cut):
                CSVTableView(table: table, cut: cut) { Task { await operations.share(artifact, state: state) } }
            case let .failed(message):
                ContentUnavailableView {
                    Label("Can't Open File", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") {
                        phase = .loading
                        attempt += 1
                    }
                }
            }
        }
        .task(id: attempt) { await load() }
        .accessibilityIdentifier("artifacts.detail.file")
    }

    private func load() async {
        guard case .loading = phase else { return }
        let hint = hint
        if (entry.size ?? 0) <= Self.downloadLimit {
            do {
                let url = try await store.download(entry)
                let table = await Task.detached(priority: .userInitiated) { () -> DelimitedTable? in
                    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                    guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
                    return DelimitedText.parse(data: data, hint: hint)
                }.value
                if let table {
                    phase = .table(table, nil)
                    return
                }
            } catch is CancellationError {
                phase = .failed("The download was cancelled.")
                return
            } catch {
                // The host may refuse a download but still show the start of the file.
            }
        }
        do {
            let text = try await store.service.readText(path: entry.path, profile: profile)
            guard !text.isBinary else {
                phase = .failed("This file isn't text.")
                return
            }
            let cut = text.isTruncated ? CSVTableCut(shown: Int64(text.text.utf8.count), total: text.byteSize) : nil
            let source = text.isTruncated ? Self.withoutPartialLine(text.text) : text.text
            let table = await Task.detached(priority: .userInitiated) { DelimitedText.parse(source, hint: hint) }.value
            phase = .table(table, cut)
        } catch is CancellationError {
            return
        } catch {
            phase = .failed(FilesErrorText.describe(error))
        }
    }

    /// A preview cut at a byte count ends in the middle of a row: that row is left out.
    private static func withoutPartialLine(_ text: String) -> String {
        guard let end = text.lastIndex(where: \.isNewline) else { return text }
        return String(text[..<end])
    }
}

/// A CSV or TSV that is only text (a ```csv block of a reply, the last text a tool wrote to a file): the same table. A small
/// text is parsed in the first frame; a big one off the main actor.
struct ArtifactInlineTable: View {
    let source: String
    let hint: DelimitedText.Delimiter
    let versionID: String?
    let share: () -> Void

    @State private var loaded: (key: Key, table: DelimitedTable)?

    private struct Key: Hashable {
        var version: String?
        var length: Int
    }

    private var key: Key { Key(version: versionID, length: source.utf8.count) }

    /// What is parsed on the spot (a few thousand cells: well under a millisecond).
    private static let synchronousLimit = 32 * 1024

    init(source: String, hint: DelimitedText.Delimiter, versionID: String?, share: @escaping () -> Void) {
        self.source = source
        self.hint = hint
        self.versionID = versionID
        self.share = share
        let key = Key(version: versionID, length: source.utf8.count)
        _loaded = State(initialValue: key.length <= Self.synchronousLimit ? (key, DelimitedText.parse(source, hint: hint)) : nil)
    }

    var body: some View {
        Group {
            if let loaded, loaded.key == key {
                CSVTableView(table: loaded.table, share: share)
                    .id(loaded.key)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: key) {
            let key = key
            guard loaded?.key != key else { return }
            let source = source
            let hint = hint
            let table = await Task.detached(priority: .userInitiated) { DelimitedText.parse(source, hint: hint) }.value
            loaded = (key, table)
        }
    }
}
