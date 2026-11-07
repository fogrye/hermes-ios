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
            Form {
                Section {
                    Picker("Source", selection: $source) {
                        ForEach(Source.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                switch source {
                case .newBranch:
                    Section {
                        TextField("Branch name", text: $name)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("worktree.name")
                        if !localBranches.isEmpty {
                            Picker("Based on", selection: $base) {
                                ForEach(localBranches) { Text($0.name).tag(Optional($0.name)) }
                            }
                        }
                    } footer: {
                        Text("A branch name has no spaces.")
                    }
                case .existing:
                    Section {
                        if freeBranches.isEmpty {
                            Text("Every branch is checked out already.").foregroundStyle(.secondary)
                        }
                        ForEach(freeBranches) { branch in
                            Button {
                                existing = branch.name
                            } label: {
                                HStack {
                                    Text(branch.name).foregroundStyle(.primary).lineLimit(1)
                                    if branch.isRemote { Text("remote").font(.caption).foregroundStyle(.secondary) }
                                    Spacer(minLength: 0)
                                    if existing == branch.name { Image(systemName: "checkmark").foregroundStyle(.tint) }
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle("New Worktree")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { create() }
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
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(checkouts.isAdding)
        .accessibilityIdentifier("worktree.sheet")
    }

    private func create() {
        guard let request else { return }
        Task {
            if await checkouts.add(request) != nil { dismiss() }
        }
    }
}
