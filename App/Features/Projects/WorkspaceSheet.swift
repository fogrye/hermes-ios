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
            List {
                Section { header }
                if !model.rows.isEmpty {
                    Section { ForEach(model.rows) { row($0) } }
                }
                if !model.recent.isEmpty {
                    Section("Recent in \(model.title)") { ForEach(model.recent) { row($0) } }
                }
                if let move = model.moveRow {
                    Section { row(move) }
                }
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
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("workspace.sheet")
    }

    private var header: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.m) {
            if let info {
                ProjectAvatar(color: info.color, glyph: info.icon, isAuto: info.isAuto, isGit: info.isGit, size: 44)
            } else {
                Image(systemName: "folder")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .background(.quaternary, in: Circle())
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.title).font(.title3.weight(.semibold)).lineLimit(1)
                Text(model.subtitle).font(.subheadline).foregroundStyle(.secondary)
                if let branch = model.branch {
                    Label(branch, systemImage: "arrow.triangle.branch")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let folder = model.folder {
                    Text(folder)
                        .font(.caption.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.top, 2)
                }
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("workspace.header")
    }

    private func row(_ row: WorkspaceSheetModel.Row) -> some View {
        Button { choose(row.action) } label: {
            HStack(spacing: Theme.Spacing.m) {
                Image(systemName: row.symbol)
                    .foregroundStyle(.tint)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title).foregroundStyle(.primary).lineLimit(1)
                    if let subtitle = row.subtitle {
                        Text(subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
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
