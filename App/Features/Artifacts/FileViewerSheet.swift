import HermesChat
import HermesCore
import HermesMarkdownUI
import SwiftUI

/// A request to show one file of the chat in the viewer: the artifact page every file link of the chat opens.
struct FileViewerRequest: Identifiable {
    let id = UUID()
    /// The artifact (the chat's own, or a page built for a plain file) and the point of its history the link belongs to.
    var link: ArtifactLink
    /// The device's copy of a file that has no host path yet (an attachment just sent).
    var local: URL?
    /// The file is a page a reply drew with `::preview`: its HTML opens with the card's theme.
    var isPreview = false

    var focus: ArtifactsModel.Focus { .init(artifact: link.artifact, isListed: link.isListed, local: local) }
}

extension View {
    /// The file viewer of a chat screen: an attachment chip, a path in a reply, a tool row's "Open", a delivered file.
    func fileViewerSheet(_ request: Binding<FileViewerRequest?>, chat: ChatViewModel) -> some View {
        modifier(FileViewerPresenter(request: request, chat: chat))
    }
}

/// Presents the viewer and runs what it asked for once the sheet is gone (a sheet cannot open another sheet or move the
/// transcript behind it), as the Artifacts sheet does.
private struct FileViewerPresenter: ViewModifier {
    @Binding var request: FileViewerRequest?
    let chat: ChatViewModel
    @State private var pending: ArtifactsSheetAction?
    @Environment(\.filesStore) private var filesStore
    @Environment(\.openFiles) private var openFiles

    func body(content: Content) -> some View {
        content.sheet(item: $request, onDismiss: runPending) { request in
            FileViewerSheet(
                request: request, model: chat.makeArtifactsModel(turn: nil, files: filesStore, focus: request.focus),
                profile: chat.target.profile,
                choose: { action in
                    pending = action
                    self.request = nil
                }
            )
        }
    }

    private func runPending() {
        guard let action = pending else { return }
        pending = nil
        switch action {
        case let .show(itemID): chat.showInTranscript(itemID: itemID)
        case let .openInFiles(path): openFiles(chat.filesLaunch(revealing: path))
        case let .mention(path): chat.mentionArtifact(path: path)
        }
    }
}

/// The sheet: the artifact's page (preview, what the chat did to it, live or stale, the actions) under a Done button.
struct FileViewerSheet: View {
    let request: FileViewerRequest
    @State private var model: ArtifactsModel
    let profile: String?
    let choose: (ArtifactsSheetAction) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.filesStore) private var filesStore
    @State private var toast: ToastMessage?

    init(
        request: FileViewerRequest,
        model: ArtifactsModel,
        profile: String?,
        choose: @escaping (ArtifactsSheetAction) -> Void
    ) {
        self.request = request
        _model = State(initialValue: model)
        self.profile = profile
        self.choose = choose
    }

    private var operations: ArtifactOperations {
        let model = model
        return ArtifactOperations(
            store: filesStore, report: { toast = $0 }, choose: choose, canMention: true,
            localFile: { model.localFile(of: $0) }
        )
    }

    var body: some View {
        NavigationStack {
            ArtifactDetailView(
                artifactID: request.link.artifact.id, model: model, profile: profile, operations: operations,
                anchor: request.link.event, versionID: request.link.version?.id, startsOnChanges: request.link.showsChanges
            )
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("fileviewer.done")
                }
            }
        }
        .environment(\.themesHTMLPage, request.isPreview)
        .toast($toast)
        .task { await model.refresh() }
        .presentationDetents([.large])
        .accessibilityIdentifier("fileviewer.sheet")
    }
}
