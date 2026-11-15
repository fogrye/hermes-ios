import HermesCore
import SwiftUI

/// What the New Project / Edit Project sheet opens for.
struct ProjectEditorRequest: Identifiable {
    enum Kind {
        case new(ProjectDraft)
        case edit(ProjectsModel.ProjectRef)
    }

    let id = UUID()
    let kind: Kind
}

/// The Projects screen (Chats menu → Projects): every agent's stored projects, active and archived, New Project, and the git
/// repositories the host knows that are not a project yet. A row opens the project.
struct ProjectsView: View {
    let session: AppSession
    @State private var manager: ProjectsManager
    @State private var editor: ProjectEditorRequest?
    @State private var finding = false
    /// A repo picked in the finder: its project form opens once the finder has gone.
    @State private var pendingDraft: ProjectDraft?
    @State private var deleting: ProjectsManager.Entry?
    @State private var didLoad = false
    @Environment(\.openChat) private var openChat

    init(session: AppSession) {
        self.session = session
        _manager = State(initialValue: ProjectsManager(projects: session.projects))
    }

    private var projects: ProjectsModel { session.projects }
    private var agents: [BotProfile] { session.bots.bots }

    /// The agents whose projects are listed: the default agent and every other one.
    private var profiles: [String?] {
        var result: [String?] = [nil]
        for bot in agents {
            let profile = ProfileScope.normalized(bot.name)
            if profile != nil, !result.contains(profile) { result.append(profile) }
        }
        return result
    }

    var body: some View {
        let active = manager.entries(archived: false)
        let archived = manager.entries(archived: true)
        return List {
            if active.isEmpty, archived.isEmpty, didLoad {
                EmptyStateView(
                    symbol: "folder", title: "No Projects",
                    message: "A project is a folder on the Hermes host that chats run in.",
                    primary: .init(title: "New Project", identifier: "projects.empty.new") {
                        editor = ProjectEditorRequest(kind: .new(ProjectDraft()))
                    }
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            if active.isEmpty, archived.isEmpty, !didLoad {
                Section {
                    ForEach(Self.samples, id: \.name) { sample in
                        ProjectRowLabel(name: sample.name, subtitle: sample.detail, isGit: true)
                    }
                } header: {
                    Text("Projects").font(.footnote.weight(.semibold)).foregroundStyle(Theme.ink2).textCase(nil)
                }
                .listRowBackground(Theme.surface)
                .redacted(reason: .placeholder)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            if !active.isEmpty {
                Section {
                    ForEach(active) { entry in row(entry) }
                } header: {
                    Text("Projects").font(.footnote.weight(.semibold)).foregroundStyle(Theme.ink2).textCase(nil)
                }
                .listRowBackground(Theme.surface)
            }
            if !archived.isEmpty {
                Section {
                    ForEach(archived) { entry in row(entry) }
                } header: {
                    Text("Archived").font(.footnote.weight(.semibold)).foregroundStyle(Theme.ink2).textCase(nil)
                }
                .listRowBackground(Theme.surface)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.ground)
        .navigationTitle("Projects")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .refreshable { await manager.load(profiles: profiles) }
        .task {
            await manager.load(profiles: profiles)
            didLoad = true
        }
        .toast(Bindable(projects).toast)
        .sheet(item: $editor) { request in
            ProjectEditorView(request: request, manager: manager, projects: projects, agents: agents)
        }
        .sheet(isPresented: $finding, onDismiss: presentPendingDraft) {
            RepoDiscoveryView(manager: manager, projects: projects) { repo in
                pendingDraft = manager.draft(for: repo, profile: nil)
            }
        }
        .confirmationDialog(
            "Delete project?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible,
            presenting: deleting
        ) { entry in
            Button("Delete Project", role: .destructive) { Task { await manager.delete(entry.ref) } }
        } message: { entry in
            Text("“\(entry.ref.project.name)” is removed from Hermes. Its folders and chats stay where they are.")
        }
        .accessibilityIdentifier("projects.screen")
    }

    private func presentPendingDraft() {
        guard let draft = pendingDraft else { return }
        pendingDraft = nil
        editor = ProjectEditorRequest(kind: .new(draft))
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button("New Project", systemImage: "folder.badge.plus") {
                    editor = ProjectEditorRequest(kind: .new(ProjectDraft()))
                }
                .accessibilityIdentifier("projects.new")
                Button("Find Repositories", systemImage: "magnifyingglass") { finding = true }
                    .accessibilityIdentifier("projects.find")
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel("Add project")
            .accessibilityIdentifier("projects.add")
        }
    }

    private func subtitle(_ entry: ProjectsManager.Entry) -> String {
        var parts = [entry.ref.project.workingDirectory.map(ProjectPath.lastComponent) ?? "No folder"]
        if entry.chatCount > 0 { parts.append(entry.chatCount == 1 ? "1 chat" : "\(entry.chatCount) chats") }
        if agents.count > 1, let agent = agents.first(where: { ProfileScope.normalized($0.name) == entry.ref.profile }) {
            parts.append(agent.title)
        }
        return parts.joined(separator: " · ")
    }

    private func row(_ entry: ProjectsManager.Entry) -> some View {
        let project = entry.ref.project
        return NavigationLink(value: ProjectRoute.project(id: entry.id)) {
            ProjectRowLabel(
                name: project.name, subtitle: subtitle(entry), color: project.color, glyph: project.icon, isGit: entry.isGit,
                isDefault: entry.isDefault
            )
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Delete", systemImage: "trash", role: .destructive) { deleting = entry }
            Button(project.archived ? "Restore" : "Archive", systemImage: project.archived ? "arrow.uturn.backward" : "archivebox") {
                Task { await manager.setArchived(entry.ref, archived: !project.archived) }
            }
            .tint(.gray)
        }
        .contextMenu {
            if !project.archived {
                Button("New Chat Here", systemImage: "square.and.pencil") { newChat(in: entry) }
                Button(
                    entry.isDefault ? "Clear Default" : "Make Default", systemImage: entry.isDefault ? "star.slash" : "star"
                ) {
                    Task { await manager.setDefault(entry.ref, isDefault: !entry.isDefault) }
                }
            }
            Button("Edit", systemImage: "pencil") { editor = ProjectEditorRequest(kind: .edit(entry.ref)) }
            Button(project.archived ? "Restore" : "Archive", systemImage: project.archived ? "arrow.uturn.backward" : "archivebox") {
                Task { await manager.setArchived(entry.ref, archived: !project.archived) }
            }
            Button("Delete", systemImage: "trash", role: .destructive) { deleting = entry }
        }
        .accessibilityIdentifier("projects.row.\(entry.id)")
    }

    private func newChat(in entry: ProjectsManager.Entry) {
        openChat(.newChat(profile: entry.ref.profile, workspace: projects.workspace(of: entry.ref.project, folder: nil)))
    }

    /// Sample rows of the first load (before any list has arrived): a few names of the length real projects have.
    private static let samples = [
        (name: "Beacon mobile app", detail: "beacon · 14 chats"),
        (name: "Documentation site", detail: "docs · 6 chats"),
        (name: "Home automation", detail: "home · 3 chats"),
    ]
}

/// What a row of the Projects screen shows; the placeholder rows of a first load use the same view.
private struct ProjectRowLabel: View {
    let name: String
    let subtitle: String
    var color: String?
    var glyph: String?
    var isGit = false
    var isDefault = false

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            ProjectAvatar(color: color, glyph: glyph, isGit: isGit, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.body.weight(.semibold)).foregroundStyle(Theme.ink).lineLimit(2)
                Text(subtitle).font(.subheadline).foregroundStyle(Theme.ink2).lineLimit(1)
            }
            Spacer(minLength: 0)
            if isDefault { DefaultTag() }
        }
    }
}
