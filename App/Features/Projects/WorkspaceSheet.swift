import HermesCore
import SwiftUI
import UIKit

extension View {
    /// The compact workspace sheet of a chat screen (opened from the composer's workspace pill).
    func workspaceSheet(_ isPresented: Binding<Bool>, model: ChatViewModel, move: @escaping () -> Void) -> some View {
        modifier(WorkspaceSheetPresenter(isPresented: isPresented, model: model, move: move))
    }
}

/// Presents the sheet and runs what a row asked for once the sheet is gone (a sheet cannot open another sheet or push a
/// screen under itself).
private struct WorkspaceSheetPresenter: ViewModifier {
    @Binding var isPresented: Bool
    let model: ChatViewModel
    let move: () -> Void
    @State private var pending: WorkspaceSheetModel.Action?
    @Environment(\.projectsModel) private var projects
    @Environment(\.filesStore) private var filesStore
    @Environment(\.openProject) private var openProject
    @Environment(\.openFiles) private var openFiles
    @Environment(\.openChat) private var openChat

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented, onDismiss: runPending) {
            WorkspaceSheet(model: sheetModel, info: model.workspace.info) { action in
                if action == .copyPath {
                    UIPasteboard.general.string = sheetModel.folder
                } else {
                    pending = action
                }
                isPresented = false
            }
        }
    }

    private var sheetModel: WorkspaceSheetModel {
        let info = model.workspace.info
        let node = info.flatMap { projects?.node(for: $0) }
        let stored = info.flatMap { projects?.ref(forProjectID: $0.projectID) }?.project.id
        return WorkspaceSheetModel(
            info: info, folder: model.workspaceFolder, node: node, storedProjectID: stored, currentChat: model.storedSessionID,
            recentChats: node.flatMap { projects?.chats(inNode: $0.id, rows: []) } ?? [],
            canBrowseFiles: filesStore != nil, canMove: projects?.isSupported == true, isMoving: model.workspace.isMoving
        )
    }

    private func runPending() {
        guard let action = pending else { return }
        pending = nil
        switch action {
        case .files: openFiles(model.filesLaunch)
        case let .project(id): openProject(.project(id: id))
        case let .chats(nodeID): openProject(.chats(nodeID: nodeID))
        case let .chat(session): openChat(.session(session))
        case .newChat:
            if let workspace = model.workspace.info?.workspace {
                openChat(.newChat(profile: model.target.profile, workspace: workspace))
            }
        case .move: move()
        case .copyPath: break
        }
    }
}

/// Where this chat runs, at a glance, with the ways into it. Medium height: the header, the rows and the project's newest
/// chats; the rest is one tap away.
struct WorkspaceSheet: View {
    let model: WorkspaceSheetModel
    let info: ChatWorkspaceInfo?
    let choose: (WorkspaceSheetModel.Action) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    if !model.rows.isEmpty {
                        GraphiteCard(radius: 18) { ForEach(model.rows) { row($0) } }
                    }
                    if !model.recent.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            GraphiteHeader("Recent in \(model.title)").padding(.horizontal, 4)
                            GraphiteCard(radius: 18) { ForEach(model.recent) { row($0) } }
                        }
                    }
                    if let move = model.moveRow {
                        GraphiteCard(radius: 18) { row(move) }
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 16)
            }
            .navigationTitle("Workspace")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("workspace.done")
                }
            }
        }
        .tint(Theme.ink)
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("workspace.sheet")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(model.title).font(.system(.title3, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(1).fadeTruncation()
                Spacer(minLength: 0)
                Text(model.subtitle).font(.footnote).foregroundStyle(Theme.ink2).lineLimit(1)
            }
            if let branch = model.branch {
                Label {
                    Text(branch).font(Font.meta(.caption)).foregroundStyle(Theme.ink).lineLimit(1).fadeTruncation()
                } icon: {
                    Image(systemName: "arrow.triangle.branch").font(.system(size: 13)).foregroundStyle(Theme.ink2)
                }
                .labelStyle(GraphiteInlineLabel(spacing: 6))
            }
            if let folder = model.folder {
                GraphitePath(path: folder)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.hairline, lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("workspace.header")
    }

    private func row(_ row: WorkspaceSheetModel.Row) -> some View {
        Button { choose(row.action) } label: {
            HStack(spacing: 12) {
                Image(systemName: row.symbol)
                    .font(.system(size: 17))
                    .foregroundStyle(Theme.ink2)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title).font(.callout).foregroundStyle(Theme.ink).lineLimit(1).fadeTruncation()
                    if let subtitle = row.subtitle {
                        Text(subtitle).font(.footnote).foregroundStyle(Theme.ink2).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if row.leadsOn { GraphiteChevron() }
            }
            .padding(.horizontal, 14).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!row.isEnabled)
        .accessibilityIdentifier(Self.identifier(for: row.action))
    }

    private static func identifier(for action: WorkspaceSheetModel.Action) -> String {
        switch action {
        case .files: "workspace.files"
        case .project: "workspace.project"
        case .chats: "workspace.chats"
        case .chat: "workspace.chat"
        case .newChat: "workspace.newChat"
        case .move: "workspace.move"
        case .copyPath: "workspace.copyPath"
        }
    }
}

private extension WorkspaceSheetModel.Row {
    /// Rows that open a screen show a chevron; New Chat Here and Copy Path act in place.
    var leadsOn: Bool {
        switch action {
        case .newChat, .copyPath: false
        default: true
        }
    }
}
