import HermesChat
import HermesCore
import SwiftUI

/// A file of the file browser on its own screen: the same page every file of a chat opens (preview, live state, Share, Save to
/// Files, Copy, Mention in Chat), built for a plain file (no changes, no history).
struct FileBrowserDetail: View {
    let entry: FileEntry
    let profile: String?

    @Environment(\.filesSession) private var session
    @Environment(\.filesStore) private var filesStore
    @State private var model: ArtifactsModel
    @State private var toast: ToastMessage?

    init(entry: FileEntry, store: FilesStore, profile: String?) {
        self.entry = entry
        self.profile = profile
        let artifact = ArtifactSet().link(
            for: ArtifactReference(kind: .file, raw: entry.path, name: entry.name), cwd: nil, source: nil
        )?.artifact ?? Artifact(
            id: "path:\(entry.path)", kind: .file, title: entry.name, location: .path(entry.path),
            events: [ArtifactEvent(id: "referenced#\(entry.path)", action: .referenced, turn: 0, itemID: "")]
        )
        _model = State(initialValue: ArtifactsModel(
            index: ArtifactsIndex(), files: store, focus: .init(artifact: artifact, isListed: false, local: nil, entry: entry)
        ) { ArtifactsInput(items: [], folder: nil, stamp: .init(itemCount: 0, lastItemID: nil, eventCount: 0, folder: nil)) })
    }

    private var operations: ArtifactOperations {
        let entry = entry
        let session = session
        return ArtifactOperations(
            store: filesStore, report: { toast = $0 },
            choose: { action in
                // Only Mention in Chat is offered here: the browser is already the place the file is in.
                if case .mention = action { session?.mention(entry) }
            },
            canMention: session?.canMention == true, canShowInChat: false, offersOpenInFiles: false
        )
    }

    var body: some View {
        ArtifactDetailView(
            artifactID: model.focus?.artifact.id ?? "", model: model, profile: profile, operations: operations
        )
        .toast($toast)
        .task { await model.refresh() }
        .accessibilityIdentifier("files.detail")
    }
}
