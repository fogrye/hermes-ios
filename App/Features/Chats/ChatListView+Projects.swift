import HermesCore
import SwiftUI

/// The Chats list grouped by project (Desktop's "Group by → Projects"): the pinned chats, then one section per project, auto
/// discovered repo and Home, each with its newest three chats and "Show all N".
extension ChatListView {
    /// `placeholder`: the loading state, the last launch's rows laid out in the cached tree (`chatRow`).
    func projectList(_ layout: ProjectLayout, placeholder: Placeholder?) -> some View {
        let forkTitles = placeholder?.forkTitles ?? model.forkParentTitles()
        return List {
            if !layout.pinned.isEmpty {
                Section {
                    ForEach(layout.pinned, id: \.key) { session in
                        chatRow(session, placeholder: placeholder, loadsMore: false, forkParentTitle: forkTitles[session.key])
                            .rowDivider(isLast: session.key == layout.pinned.last?.key)
                    }
                } header: {
                    Text("Pinned")
                        .accessibilityIdentifier("chats.section.pinned")
                }
            }
            ForEach(layout.sections) { section in
                Section {
                    ForEach(section.rows, id: \.key) { session in
                        chatRow(session, placeholder: placeholder, loadsMore: false, forkParentTitle: forkTitles[session.key])
                            .rowDivider(isLast: session.key == section.rows.last?.key)
                    }
                    if section.rows.isEmpty {
                        Text("No chats yet")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .listRowSeparator(.hidden)
                            .accessibilityIdentifier("chats.project.\(section.id).empty")
                    }
                    if section.hiddenCount > 0 || (section.isExpanded && section.total > ProjectGrouping.previewLimit) {
                        ShowAllRow(section: section) { toggle(section) }
                    }
                } header: {
                    ProjectSectionHeader(
                        header: section.header, total: section.total, isDefault: projects.lists[""]?.activeID == section.id,
                        open: { openNode(for: section.header) },
                        newChat: { startChat(in: section.header) },
                        makeDefault: { Task { await projects.setActive(section.header.isDeclared ? section.id : nil, profile: nil) } }
                    )
                }
            }
        }
        .listStyle(.plain)
        .refreshable { await refreshAll() }
        // Rows come, go and move between projects; "Show all" opens and closes. Both animate.
        .animation(.snappy, value: layoutKey(layout))
        .accessibilityIdentifier("chats.projectList")
    }

    /// Changes when rows are inserted, removed or move between sections, or a section opens or closes.
    private func layoutKey(_ layout: ProjectLayout) -> [String] {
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
    let isDefault: Bool
    let open: () -> Void
    let newChat: () -> Void
    let makeDefault: () -> Void

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Button(action: open) {
                HStack(spacing: Theme.Spacing.s) {
                    ProjectAvatar(
                        color: header.color, glyph: header.icon, isAuto: header.isAuto, isNoProject: header.isNoProject,
                        isGit: header.isGit, size: 26
                    )
                    Text(header.label)
                        .lineLimit(1)
                    if isDefault { DefaultTag() }
                    Spacer(minLength: 0)
                    Text("\(total)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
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
                Image(systemName: "ellipsis")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 28)
                    .contentShape(.rect)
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
                .foregroundStyle(.tint)
                .padding(.leading, dynamicTypeSize.isAccessibilitySize ? 0 : RowAvatar.separatorInset(scale: scale))
                .padding(.vertical, Theme.Spacing.xxs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .listRowSeparator(.hidden)
        .accessibilityIdentifier("chats.project.\(section.id).showAll")
    }
}
