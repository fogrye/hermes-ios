import HermesChat
import HermesCore
import SwiftUI

/// A conversation: the transcript (`ChatTranscriptView`), the composer in the bottom safe-area inset, the header menu.
struct ChatView: View {
    let model: ChatViewModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.connectionStatus) private var connectionStatus
    @State private var viewing: MessageAttachment?
    @State private var selecting: SelectableText?
    @State private var toast: ToastMessage?
    @State private var isRenaming = false
    @State private var renameText = ""
    @State private var isConfirmingDelete = false

    var body: some View {
        ChatTranscriptView(model: model, viewing: $viewing, selecting: $selecting)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ComposerView(model: model.composer, onSend: model.send, onStop: model.stop)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarVisibility(.hidden, for: .tabBar)
            .navigationTitle(model.title)
            .toolbar { toolbar }
            .toast($toast)
            .sheet(item: $selecting) { SelectTextSheet(item: $0) }
            .task { await model.run() }
            .onChange(of: model.errorMessage) { _, message in
                guard let message else { return }
                toast = .error(message)
                model.errorMessage = nil
            }
            .background { DraftPersistence(composer: model.composer, save: model.saveDraft) }
            .toolbarVisibility(viewing == nil ? .automatic : .hidden, for: .navigationBar)
            .statusBarHidden(viewing != nil)
            .overlay {
                // An overlay, not a cover: presenting a cover makes this screen disappear, which stops the live stream.
                if let attachment = viewing {
                    ImageViewer(attachment: attachment, images: model.images) { viewing = nil }
                        .transition(.opacity)
                }
            }
            .animation(.smooth(duration: 0.2), value: viewing == nil)
            .alert("Rename session", isPresented: $isRenaming) {
                TextField(SessionSummary.untitledTitle, text: $renameText)
                Button("Cancel", role: .cancel) {}
                Button("Rename") { Task { await model.rename(to: renameText) } }
            } message: {
                Text("Leave empty to clear.")
            }
            .confirmationDialog("Delete session?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    Task { if await model.delete() { dismiss() } }
                }
            } message: {
                Text("This permanently removes the conversation.")
            }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            VStack(spacing: 0) {
                Text(model.title)
                    .font(.headline)
                    .lineLimit(1)
                    .contentTransition(.interpolate)
                // The subtitle line is always laid out (a blank one while the model is unknown): the title never
                // moves when the model name arrives.
                Text(connectionStatus?.display?.text ?? model.modelSubtitle ?? " ")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .contentTransition(.opacity)
            }
            .animation(.smooth(duration: 0.3), value: model.title)
            .animation(.smooth(duration: 0.3), value: model.modelSubtitle)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("chat.title")
        }
        if model.canManageSession {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Rename", systemImage: "pencil") {
                        renameText = model.title == SessionSummary.untitledTitle ? "" : model.title
                        isRenaming = true
                    }
                    Button(model.isPinned ? "Unpin" : "Pin", systemImage: model.isPinned ? "pin.slash" : "pin") {
                        Task { await model.togglePinned() }
                    }
                    Divider()
                    Button("Delete", systemImage: "trash", role: .destructive) { isConfirmingDelete = true }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("Chat options")
                .accessibilityIdentifier("chat.menu")
            }
        }
    }
}
