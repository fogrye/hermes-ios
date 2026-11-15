import HermesCore
import SwiftUI

/// New worktree for a branch: a new branch (named, from a base) or an existing one that is not checked out anywhere.
struct NewWorktreeSheet: View {
    enum Source: String, CaseIterable, Identifiable {
        case newBranch = "New Branch"
        case existing = "Existing Branch"

        var id: String { rawValue }
    }

    let checkouts: ProjectCheckouts
    @Bindable var projects: ProjectsModel
    @State private var source = Source.newBranch
    @State private var name = ""
    @State private var base: String?
    @State private var existing: String?
    @Environment(\.dismiss) private var dismiss

    private var branches: [GitBranch] { checkouts.branches }
    private var localBranches: [GitBranch] { branches.filter { !$0.isRemote } }
    private var freeBranches: [GitBranch] { branches.filter { !$0.checkedOut } }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var request: NewWorktreeRequest? {
        switch source {
        case .newBranch:
            guard !trimmedName.isEmpty, !trimmedName.contains(where: \.isWhitespace) else { return nil }
            return .newBranch(name: trimmedName, base: base ?? localBranches.first(where: \.isDefault)?.name)
        case .existing:
            return existing.map(NewWorktreeRequest.existingBranch)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    GraphiteSegmented(
                        items: Source.allCases.map { (id: $0, title: $0.rawValue) }, selection: $source,
                        trackRadius: 20, thumbRadius: 17, identifier: "worktree.source"
                    )
                    switch source {
                    case .newBranch: newBranchCard
                    case .existing: existingCard
                    }
                }
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 16)
            }
            .background(Theme.ground)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 1) {
                        Text("New Worktree").font(.headline).foregroundStyle(Theme.ink)
                        Text(ProjectPath.lastComponent(checkouts.repoPath)).graphiteMeta(.caption2).lineLimit(1)
                    }
                }
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    GraphiteSheetAction(title: "Create") { create() }
                        .disabled(request == nil || checkouts.isAdding)
                        .accessibilityIdentifier("worktree.create")
                }
            }
            .task {
                await checkouts.loadBranches()
                base = base ?? localBranches.first(where: \.isDefault)?.name
            }
            .toast($projects.toast)
        }
        .tint(Theme.ink)
        .presentationDetents([.large])
        .interactiveDismissDisabled(checkouts.isAdding)
        .accessibilityIdentifier("worktree.sheet")
    }

    private var newBranchCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            GraphiteCard {
                TextField("Branch name", text: $name)
                    .font(Font.meta(.callout))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                    .accessibilityIdentifier("worktree.name")
                if !localBranches.isEmpty {
                    Menu {
                        Picker("Based on", selection: $base) {
                            ForEach(localBranches) { Text($0.name).tag(Optional($0.name)) }
                        }
                    } label: {
                        GraphiteRow(title: "Based on") {
                            Text(base ?? "").font(Font.meta(.footnote)).foregroundStyle(Theme.ink2).lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Theme.chevron)
                        }
                    }
                    .accessibilityIdentifier("worktree.base")
                }
            }
            Text("A branch name has no spaces.").font(.footnote).lineSpacing(1).foregroundStyle(Theme.ink3).padding(.horizontal, 4)
        }
    }

    private var existingCard: some View {
        GraphiteCard {
            if freeBranches.isEmpty {
                GraphiteRow(title: "Every branch is checked out already.", titleColor: Theme.ink2) { EmptyView() }
            }
            ForEach(freeBranches) { branch in
                Button {
                    existing = branch.name
                } label: {
                    HStack(spacing: 8) {
                        Text(branch.name).font(Font.meta(.subheadline)).foregroundStyle(Theme.ink).lineLimit(1).fadeMiddleTruncation()
                        if branch.isRemote { Text("remote").font(Font.meta(.caption2)).foregroundStyle(Theme.ink3) }
                        Spacer(minLength: 0)
                        GraphiteCheck(isOn: existing == branch.name)
                    }
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func create() {
        guard let request else { return }
        Task {
            if await checkouts.add(request) != nil { dismiss() }
        }
    }
}
