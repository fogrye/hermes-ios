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
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        GraphiteHeader("Not a project yet")
                        Spacer(minLength: 0)
                        Text("chats").graphiteMeta(.caption)
                    }
                    .padding(.horizontal, 4)
                    if repos?.isEmpty == true {
                        ContentUnavailableView {
                            Label("No Repositories", systemImage: "arrow.triangle.branch")
                        } description: {
                            Text("Every repository Hermes knows is a project already. Scan the host to look for more.")
                        }
                    }
                    if repos?.isEmpty != true || isScanning {
                        GraphiteCard {
                            ForEach(repos ?? []) { repo in row(repo) }
                            if repos == nil || isScanning {
                                HStack(spacing: 10) {
                                    ProgressView().controlSize(.small)
                                    Text("Looking for repositories…").font(.subheadline).foregroundStyle(Theme.ink2)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 14)
                                .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                            }
                        }
                    }
                    Text("Repositories Hermes has chatted in. Pick one to make it a project; Scan Host looks through more folders.")
                        .font(.footnote).lineSpacing(1).foregroundStyle(Theme.ink3).padding(.horizontal, 4)
                }
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 16)
            }
            .background(Theme.ground)
            .navigationTitle("Repositories")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    GraphiteSheetAction(title: "Scan Host") { Task { await scan() } }
                        .disabled(isScanning)
                        .accessibilityIdentifier("projects.scan")
                }
            }
            .task { repos = await manager.discoverRepos(scan: false, profile: nil) ?? [] }
            .toast($projects.toast)
        }
        .tint(Theme.ink)
        .presentationDetents([.large])
        .accessibilityIdentifier("projects.finder")
    }

    private func row(_ repo: DiscoveredRepo) -> some View {
        Button {
            dismiss()
            pick(repo)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.triangle.branch").font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.ink2)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(repo.label).font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink).lineLimit(1).fadeTruncation()
                    GraphitePath(path: repo.root)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if repo.sessions > 0 {
                    Text("\(repo.sessions)").font(Font.meta(.subheadline)).foregroundStyle(Theme.ink3).monospacedDigit()
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("projects.repo.\(repo.label)")
    }

    private func scan() async {
        isScanning = true
        defer { isScanning = false }
        if let found = await manager.discoverRepos(scan: true, profile: nil) { repos = found }
    }
}
