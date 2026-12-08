import HermesCore
import SwiftUI

/// The Chats list grouped by project (Desktop's "Group by → Projects"): the pinned chats, then one section per project, auto
/// discovered repo and Home, each with its newest three chats and "Show all N".
extension ChatListView {
    /// `placeholder`: the loading state, the last launch's rows laid out in the cached tree (`chatRow`).
    @ViewBuilder func projectRows(_ layout: ProjectLayout, placeholder: Placeholder?) -> some View {
        let forkTitles = placeholder?.forkTitles ?? model.forkParentTitles()
        if !layout.pinned.isEmpty {
            Section {
                ForEach(layout.pinned, id: \.key) { session in
                    chatRow(session, placeholder: placeholder, loadsMore: false, forkParentTitle: forkTitles[session.key])
                        .rowDivider(isLast: session.key == layout.pinned.last?.key)
                        .listRowInsets(.vertical, Theme.Spacing.xs)
                }
            } header: {
                Text("Pinned")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.ink2)
                    .textCase(nil)
                    .padding(.top, Theme.Spacing.m)
                    .accessibilityIdentifier("chats.section.pinned")
            }
        }
        ForEach(layout.sections) { section in
            Section {
                ForEach(branchGroups(of: section.rows), id: \.id) { group in
                    if let branch = group.branch { BranchHeader(name: branch) }
                    ForEach(group.rows, id: \.key) { session in
                        chatRow(
                            session, placeholder: placeholder, loadsMore: false, forkParentTitle: forkTitles[session.key], grouped: true
                        )
                            .rowDivider(
                                isLast: session.key == group.rows.last?.key,
                                leadingInset: Self.groupedIndent + RowAvatar.size(base: Self.groupedAvatar, scale: 1) + Theme.Spacing.m
                            )
                            .listRowInsets(.vertical, 0)
                    }
                }
                if section.rows.isEmpty, section.noun == nil {
                    Text("No chats yet")
                        .font(.subheadline)
                        .foregroundStyle(Theme.ink2)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier("chats.project.\(section.id).empty")
                }
                if section.hiddenCount > 0 || (section.isExpanded && section.total > ProjectGrouping.previewLimit) {
                    ShowAllRow(section: section) { toggle(section) }
                }
            } header: {
                ProjectSectionHeader(
                    header: section.header, total: section.total, noun: section.noun,
                    isDefault: projects.lists[""]?.activeID == section.id,
                    open: { openNode(for: section.header) },
                    newChat: { startChat(in: section.header) },
                    makeDefault: { Task { await projects.setActive(section.header.isDeclared ? section.id : nil, profile: nil) } }
                )
            }
        }
    }

    /// A project's rows split by the git branch they run on, in order of first appearance (the board's branch sub-headers).
    /// Chats without a branch stay together with no header; a project none of whose chats carries a branch has a single
    /// headerless group.
    struct BranchGroup: Identifiable {
        var branch: String?
        var rows: [SessionSummary]
        var id: String { branch ?? "" }
    }

    func branchGroups(of rows: [SessionSummary]) -> [BranchGroup] {
        var groups: [BranchGroup] = []
        for row in rows {
            let branch = row.gitBranch.flatMap { $0.isEmpty ? nil : $0 }
            if let index = groups.firstIndex(where: { $0.branch == branch }) {
                groups[index].rows.append(row)
            } else {
                groups.append(BranchGroup(branch: branch, rows: [row]))
            }
        }
        return groups
    }

    /// Changes when rows are inserted, removed or move between sections, or a section opens or closes.
    func layoutKey(_ layout: ProjectLayout) -> [String] {
        layout.pinned.map { "pinned:\($0.key.storageKey)" }
            + layout.sections.flatMap { section in
                ["\(section.id):\(section.isExpanded)"] + section.rows.map { "\(section.id):\($0.key.storageKey)" }
            }
    }

    /// "Show all N" / "Show fewer": the rows open in place; chats older than the loaded pages are fetched meanwhile.
    private func toggle(_ section: ProjectSection) {
        let opening = !section.isExpanded
        withAnimation(.snappy) { projects.toggleExpanded(section.id) }
        guard opening else { return }
        Task { [model, projects] in
            await model.loadMore(until: {
                let layout = projects.layout(rows: model.sessions, pinned: model.pinnedRows)
                guard let current = layout?.sections.first(where: { $0.id == section.id }) else { return true }
                return current.rows.count >= current.total
            })
        }
    }

    private func openNode(for header: ProjectHeader) {
        openProject(.chats(nodeID: header.id))
    }

    private func startChat(in header: ProjectHeader) {
        open(.newChat(profile: nil, workspace: projects.workspace(forNode: header.id)))
    }
}

/// A project's header in the grouped list: its look, name and chat count; a tap opens the project, the menu starts a chat
/// there or makes it the default.
struct ProjectSectionHeader: View {
    let header: ProjectHeader
    let total: Int
    /// What a status chip keeps ("waiting"): the header counts those rows, not the project's chats.
    let noun: String?
    let isDefault: Bool
    let open: () -> Void
    let newChat: () -> Void
    let makeDefault: () -> Void

    /// "3 chats · 2 branches": the chats the project has and, for a git project, its branches and worktrees; "2 waiting" while a
    /// status chip narrows the list (the rows under the header are exactly these).
    private var meta: String {
        if let noun { return "\(total) \(noun)" }
        var text = total == 1 ? "1 chat" : "\(total) chats"
        if header.branchCount > 0 { text += " · \(header.branchCount) \(header.branchCount == 1 ? "branch" : "branches")" }
        return text
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Button(action: open) {
                HStack(spacing: Theme.Spacing.s) {
                    ProjectAvatar(
                        color: header.color, glyph: header.icon, isAuto: header.isAuto, isNoProject: header.isNoProject,
                        isGit: header.isGit, size: 26, tile: true
                    )
                    Text(header.label)
                        .font(.callout.weight(.semibold))
                        .tracking(-0.2)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if isDefault { DefaultTag() }
                    Text(meta)
                        .font(Font.meta(.caption2))
                        .foregroundStyle(Theme.ink3)
                        .lineLimit(1)
                        .fadeTruncation()
                        // Narrowed by a chip, the count is what the header is for: a long name gives way to it.
                        .layoutPriority(noun == nil ? 0 : 2)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Opens the project")
            Menu {
                Button(header.isNoProject ? "New Chat" : "New Chat Here", systemImage: "square.and.pencil", action: newChat)
                if header.isDeclared {
                    Button(
                        isDefault ? "Clear Default" : "Make Default", systemImage: isDefault ? "star.slash" : "star",
                        action: makeDefault
                    )
                }
            } label: {
                Image(systemName: "plus")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                    .frame(width: 32, height: 32)
                    .background(Theme.fill, in: .circle)
                    .contentShape(.circle)
            }
            .accessibilityLabel("Project options")
            .accessibilityIdentifier("chats.project.\(header.id).menu")
        }
        .textCase(nil)
        .accessibilityIdentifier("chats.project.\(header.id)")
    }
}

/// "Show all 9" under a project's newest chats; "Show fewer" once they are open. Its text starts at the chats' text column.
private struct ShowAllRow: View {
    let section: ProjectSection
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var body: some View {
        Button(action: action) {
            Text(section.isExpanded ? "Show fewer" : "Show all \(section.total)")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.ink)
                .padding(.leading, dynamicTypeSize.isAccessibilitySize ? 0 : RowAvatar.separatorInset(scale: scale))
                .padding(.vertical, Theme.Spacing.xxs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .accessibilityIdentifier("chats.project.\(section.id).showAll")
    }
}

/// "⑂ steer-migration": the branch the chats under it run on, in mono, in line with the chats' text.
private struct BranchHeader: View {
    let name: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.triangle.branch").font(.system(size: 11, weight: .semibold))
            Text(name).font(Font.meta(.caption)).lineLimit(1).fadeMiddleTruncation()
            Spacer(minLength: 0)
        }
        .foregroundStyle(Theme.ink2)
        .padding(.leading, ChatListView.groupedIndent)
        .listRowInsets(.init(top: Theme.Spacing.s, leading: Theme.Spacing.l, bottom: 2, trailing: Theme.Spacing.l))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("chats.branch.\(name)")
    }
}
