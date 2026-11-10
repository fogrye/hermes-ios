import Foundation
import HermesChat
import HermesCore
import HermesMarkdownUI

/// A request to bring a transcript row into view (from the artifacts sheet's "Show in Chat").
struct TranscriptJump: Equatable {
    let token = UUID()
    /// The row (a tool group, a message) that holds the item.
    var rowID: String
    /// The first entry of that row: what the stack scrolls to.
    var entryID: String
}

extension ChatViewModel {
    /// What the sheet derives from, read when it needs it (never per streamed batch).
    func artifactsInput() -> ArtifactsInput {
        let items = transcript.items
        let folder = workspaceFolder
        return ArtifactsInput(
            items: items, folder: folder,
            stamp: .init(
                itemCount: items.count, lastItemID: items.last?.id, eventCount: eventCount, folder: folder,
                revision: transcriptRevision
            )
        )
    }

    /// The sheet's model; it reads the chat only through `artifactsInput()`, weakly. `focus`: the viewer of one file.
    func makeArtifactsModel(turn: Int?, files: FilesStore?, focus: ArtifactsModel.Focus? = nil) -> ArtifactsModel {
        ArtifactsModel(index: artifactsIndex, turn: turn, files: files, focus: focus) { [weak self] in
            self?.artifactsInput()
                ?? ArtifactsInput(items: [], folder: nil, stamp: .init(itemCount: 0, lastItemID: nil, eventCount: 0, folder: nil))
        }
    }

    /// How this chat's html and svg blocks find the other versions of their page, for the canvas viewer: the same derivation the
    /// Artifacts sheet reads (cached, off the main actor), looked up by the page's text. Holds the chat weakly.
    var canvasResolver: CanvasResolver {
        if let resolver = artifactsIndex.canvasResolver { return resolver }
        let resolver = CanvasResolver { [weak self] kind, source in
            guard let self else { return nil }
            return await artifactsIndex.current(for: artifactsInput()).canvas(kind: kind, source: source)
        }
        artifactsIndex.canvasResolver = resolver
        return resolver
    }

    /// Opens the artifacts of this chat (`turn`: of one turn only).
    func showArtifacts(turn: Int? = nil) {
        controls.artifacts = ArtifactsRequest(turn: turn)
    }

    /// Scrolls the transcript to the row that holds `itemID`: pages in older rows until it is part of the rendered window.
    /// A tool call whose rows are hidden by the display preferences lands on the next row that shows.
    func showInTranscript(itemID: String) {
        var attempts = 0
        while attempts < 200 {
            if let jump = presentation.jump(toItem: itemID, visible: rows) {
                jumpRequest = jump
                return
            }
            guard hasEarlierRows else { return }
            showEarlier()
            attempts += 1
        }
    }

    /// Puts `@file:path` (relative to the chat's folder when inside it) into the composer.
    func mentionArtifact(path: String) {
        let folder = workspaceFolder.map(ArtifactDerivation.normalized(path:))
        composer.mention(FileReference.mention(path: ArtifactDerivation.normalized(path: path), isDirectory: false, relativeTo: folder))
    }

    /// The file browser opened on the folder that holds `path`.
    func filesLaunch(revealing path: String) -> FilesLaunch {
        var launch = filesLaunch(picking: false)
        if let parent = FilePaths.parent(of: path) { launch.start = .folder(parent) }
        return launch
    }

    /// The file browser opened on `path`, a folder a message names.
    func filesLaunch(openingFolder path: String) -> FilesLaunch {
        var launch = filesLaunch(picking: false)
        launch.start = .folder(path)
        return launch
    }
}

extension RowPresentation {
    /// The row that shows `itemID` and the entry to scroll to, among `visible` (the rendered window under the display
    /// preferences); `nil` when it is not there (older than the window, or hidden with nothing shown after it).
    func jump(toItem itemID: String, visible: [ChatRow]) -> TranscriptJump? {
        if let row = visible.first(where: { Self.holds($0, itemID: itemID) }) { return Self.jump(to: row) }
        // Hidden by the display preferences: the item sits in a row between the window's visible rows.
        let window = Set(visible.map(\.id))
        let all = allRows
        guard let at = all.firstIndex(where: { Self.holds($0, itemID: itemID) }),
              let first = visible.first, let firstAt = all.firstIndex(where: { $0.id == first.id }), at >= firstAt
        else { return nil }
        for row in all[at...] where window.contains(row.id) { return Self.jump(to: row) }
        return nil
    }

    private static func holds(_ row: ChatRow, itemID: String) -> Bool {
        switch row {
        case let .tools(_, tools): tools.contains { $0.id == itemID }
        case let .user(message): message.id == itemID
        case let .assistant(message): message.id == itemID
        case let .reasoning(block): block.id == itemID
        default: false
        }
    }

    private static func jump(to row: ChatRow) -> TranscriptJump {
        let entry = if case let .assistant(message) = row { TranscriptEntry.blockID(of: message.id, at: 0) } else { row.id }
        return TranscriptJump(rowID: row.id, entryID: entry)
    }
}
