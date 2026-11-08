import HermesCore
import SwiftUI

/// What the composer needs to show a chat's workspace: the pill beside the model pill, and "Files in <project>" in the "+"
/// menu. Built by the chat screen, which knows what a tap leads to.
struct ComposerWorkspace {
    let state: ChatWorkspaceState
    /// A new chat: the pill says "choose where this chat runs"; a started chat: it opens the workspace sheet.
    let isNewChat: Bool
    let tap: () -> Void
    /// "Files in Beacon", `nil` when the dashboard cannot browse files.
    let browseTitle: String?
    let browse: (() -> Void)?

    /// The pill exists when the chat has a project, or the agent has projects to choose from (decided when the chat opens, from
    /// the cached project tree, so it is in the first frame).
    var isVisible: Bool { state.info != nil || state.offersRunIn }
}

/// The project and branch a chat runs in, as a pill in the composer's row of context pills (model, reasoning). A new chat's
/// pill picks where the chat runs; a started chat's opens the workspace sheet. Only its text is replaced when the branch or
/// the project changes; it never appears or goes later.
struct WorkspacePill: View {
    let workspace: ComposerWorkspace

    /// Extra hit height above and below the pill (44pt in all); the row's layout gives it back.
    private static let hitInset: CGFloat = 7
    /// A long project or branch name is cut after this many characters; the model pill keeps its room.
    private static let nameLimit = 18
    private static let branchLimit = 16

    var body: some View {
        let info = workspace.state.info
        Button(action: workspace.tap) {
            HStack(spacing: Theme.Spacing.xs) {
                if let info {
                    ProjectAvatar(color: info.color, glyph: info.icon, isAuto: info.isAuto, isGit: info.isGit, size: 18)
                    Text(Self.clipped(info.name, Self.nameLimit)).lineLimit(1)
                    if let branch = info.branch {
                        Image(systemName: "arrow.triangle.branch").font(.system(size: 10, weight: .semibold)).opacity(0.7)
                        Text(Self.clipped(branch, Self.branchLimit)).lineLimit(1).opacity(0.75).contentTransition(.opacity)
                    }
                } else {
                    Image(systemName: "folder").font(.system(size: 12))
                    Text("No project").lineLimit(1)
                }
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).opacity(0.6)
            }
            .pillStyle()
        }
        .buttonStyle(.plain)
        .layoutPriority(1)
        .padding(.vertical, -Self.hitInset)
        .accessibilityLabel(accessibilityText(info))
        .accessibilityHint(workspace.isNewChat ? "Choose where this chat runs" : "Shows the workspace")
        .accessibilityIdentifier("chat.workspace")
    }

    private func accessibilityText(_ info: ChatWorkspaceInfo?) -> String {
        guard let info else { return "No project" }
        return info.branch.map { "Project \(info.name), branch \($0)" } ?? "Project \(info.name)"
    }

    /// `text` cut to `limit` characters, with an ellipsis.
    nonisolated static func clipped(_ text: String, _ limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit - 1)) + "…"
    }
}
