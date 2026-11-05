import HermesChat
import HermesCore
import SwiftUI

/// A conversation: streaming transcript anchored at the bottom, composer in the bottom safe-area inset.
struct ChatView: View {
    let model: ChatViewModel

    @Environment(\.dismiss) private var dismiss
    @State private var scrollPosition = ScrollPosition(edge: .bottom)
    @State private var isAtBottom = true
    @State private var viewing: MessageAttachment?
    @State private var toast: ToastMessage?
    @State private var isRenaming = false
    @State private var renameText = ""
    @State private var isConfirmingDelete = false

    init(model: ChatViewModel) {
        self.model = model
    }

    var body: some View {
        content
            .overlay(alignment: .bottomTrailing) {
                if !isAtBottom, !model.rows.isEmpty {
                    ScrollToBottomButton(isStreaming: model.isRunning) { scrollToBottom() }
                        .padding(.trailing, Theme.Spacing.l)
                        .padding(.bottom, Theme.Spacing.s)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ComposerView(model: model.composer, onSend: model.send, onStop: model.stop)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarVisibility(.hidden, for: .tabBar)
            .navigationTitle(model.title)
            .toolbar { toolbar }
            .toast($toast)
            .task { await model.run() }
            .onChange(of: model.errorMessage) { _, message in
                guard let message else { return }
                toast = .error(message)
                model.errorMessage = nil
            }
            .onChange(of: model.sendCount) { scrollToBottom() }
            .fullScreenCover(item: $viewing) { attachment in
                ImageViewer(attachment: attachment, images: model.images)
            }
            .alert("Rename session", isPresented: $isRenaming) {
                TextField("Untitled session", text: $renameText)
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

    // MARK: Transcript

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .failed(let message) where model.rows.isEmpty:
            ContentUnavailableView {
                Label("Couldn't open chat", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try again") { Task { await model.reload() } }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("chat.reload")
            }
        case .loading where model.rows.isEmpty:
            TranscriptSkeleton()
        default:
            transcript
        }
    }

    private var transcript: some View {
        let rows = model.rows
        let retryID = retryNoticeID(in: rows)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Spacing.l) {
                ForEach(rows) { row in
                    ChatRowView(row: row, model: model, offersRetry: row.id == retryID, onOpenImage: { viewing = $0 })
                        .equatable()
                        .transition(.opacity.combined(with: .offset(y: 8)))
                }
                if model.showsStatusLine {
                    StatusLine(text: model.statusLabel, startedAt: model.transcript.turnStartedAt)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.top, Theme.Spacing.s)
            .padding(.bottom, Theme.Spacing.l)
            .animation(.smooth(duration: 0.25), value: rows.count)
            .animation(.smooth(duration: 0.2), value: model.showsStatusLine)
        }
        .defaultScrollAnchor(.bottom)
        .scrollPosition($scrollPosition)
        .scrollDismissesKeyboard(.interactively)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.visibleRect.maxY >= geometry.contentSize.height - 48
        } action: { _, atBottom in
            withAnimation(.snappy(duration: 0.2)) { isAtBottom = atBottom }
        }
        .overlay {
            if rows.isEmpty, model.phase == .ready { EmptyChat(isBot: isBot) }
        }
        .accessibilityIdentifier("chat.transcript")
    }

    private var isBot: Bool {
        if case .bot = model.target { return true }
        return false
    }

    private func retryNoticeID(in rows: [ChatRow]) -> String? {
        guard !model.isRunning, case let .notice(notice)? = rows.last, notice.kind == .error else { return nil }
        return rows.last?.id
    }

    private func scrollToBottom() {
        withAnimation(.smooth) { scrollPosition.scrollTo(edge: .bottom) }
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
                if let subtitle = model.modelSubtitle {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .transition(.opacity)
                }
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
                        renameText = model.title == "Untitled session" ? "" : model.title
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

/// Empty conversation placeholder.
private struct EmptyChat: View {
    let isBot: Bool

    var body: some View {
        Image(systemName: isBot ? "person.crop.circle.badge.questionmark" : "sparkles")
            .font(.system(size: 44, weight: .light))
            .foregroundStyle(.tertiary)
            .symbolEffect(.pulse, options: .repeat(2))
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

/// Redacted placeholder rows while the stored transcript loads.
private struct TranscriptSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            HStack {
                Spacer(minLength: 80)
                RoundedRectangle(cornerRadius: Theme.Radius.bubble).fill(.quaternary).frame(height: 44)
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                ForEach([1.0, 0.92, 0.6], id: \.self) { fraction in
                    RoundedRectangle(cornerRadius: 6).fill(.quaternary)
                        .frame(height: 14)
                        .containerRelativeFrame(.horizontal) { width, _ in (width - 32) * fraction }
                }
            }
            Spacer()
        }
        .padding(Theme.Spacing.l)
        .shimmering()
        .accessibilityLabel("Opening chat")
        .accessibilityIdentifier("chat.loading")
    }
}
