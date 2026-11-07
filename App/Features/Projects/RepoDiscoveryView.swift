import HermesCore
import SwiftUI

/// Git repositories the host knows (from its chats, and, with "Scan Host", from the folders it scans) that are not a project
/// yet. Picking one opens the New Project form with that repo as its folder.
struct RepoDiscoveryView: View {
    let manager: ProjectsManager
    @Bindable var projects: ProjectsModel
    let pick: (DiscoveredRepo) -> Void
    @State private var repos: [DiscoveredRepo]?
    @State private var isScanning = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let repos {
                    if repos.isEmpty {
                        ContentUnavailableView {
                            Label("No Repositories", systemImage: "arrow.triangle.branch")
                        } description: {
                            Text("Every repository Hermes knows is a project already. Scan the host to look for more.")
                        }
                        .listRowBackground(Color.clear)
                    }
                    ForEach(repos) { repo in
                        Button {
                            dismiss()
                            pick(repo)
                        } label: {
                            HStack(spacing: Theme.Spacing.m) {
                                ProjectAvatar(isAuto: true, isGit: true, size: 36)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(repo.label).foregroundStyle(.primary).lineLimit(1)
                                    Text(repo.root)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer(minLength: 0)
                                if repo.sessions > 0 {
                                    Text("\(repo.sessions)").font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                                }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("projects.repo.\(repo.label)")
                    }
                } else {
                    HStack {
                        ProgressView()
                        Text("Looking for repositories…").foregroundStyle(.secondary)
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Repositories")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Scan Host") { Task { await scan() } }
                        .disabled(isScanning)
                        .accessibilityIdentifier("projects.scan")
                }
            }
            .task { repos = await manager.discoverRepos(scan: false, profile: nil) ?? [] }
            .toast($projects.toast)
        }
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("projects.finder")
    }

    private func scan() async {
        isScanning = true
        defer { isScanning = false }
        if let found = await manager.discoverRepos(scan: true, profile: nil) { repos = found }
    }
}
