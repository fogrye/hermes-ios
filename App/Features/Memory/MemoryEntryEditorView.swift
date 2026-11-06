import HermesCore
import SwiftUI
import UIKit

/// Creates the editor model once per pushed screen (the list re-evaluates its body often).
struct MemoryEntryEditorHost: View {
    @State private var editor: MemoryEntryEditorViewModel
    let agentTitle: String

    init(model: MemoryViewModel, entry: MemoryEntry, agentTitle: String) {
        _editor = State(initialValue: model.makeEditor(for: entry))
        self.agentTitle = agentTitle
    }

    var body: some View {
        MemoryEntryEditorView(model: editor, agentTitle: agentTitle)
    }
}

/// Full-screen editor of one memory entry: Save / Cancel, conflict-safe, with the file's budget under the text.
struct MemoryEntryEditorView: View {
    @Bindable var model: MemoryEntryEditorViewModel
    let agentTitle: String
    @Environment(\.dismiss) private var dismiss
    @State private var isConfirmingDiscard = false

    var body: some View {
        VStack(spacing: 0) {
            TextEditor(text: $model.text)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, Theme.Spacing.m)
                .accessibilityIdentifier("memory.editor.text")
            footer
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(model.file.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    if model.hasChanges { isConfirmingDiscard = true } else { dismiss() }
                }
                .accessibilityIdentifier("memory.editor.cancel")
            }
            ToolbarItem(placement: .confirmationAction) {
                if model.isSaving {
                    ProgressView()
                } else {
                    Button("Save") { Task { if await model.save() { dismiss() } } }
                        .disabled(!model.canSave)
                        .accessibilityIdentifier("memory.editor.save")
                }
            }
        }
        .task { await model.refresh() }
        .confirmationDialog("Discard your changes?", isPresented: $isConfirmingDiscard, titleVisibility: .visible) {
            Button("Discard Changes", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        }
        .alert(
            model.conflict?.theirs == nil ? "Memory removed" : "Memory changed elsewhere",
            isPresented: Binding(get: { model.conflict != nil }, set: { if !$0 { model.conflict = nil } })
        ) {
            if model.conflict?.theirs != nil {
                Button("Keep Mine") { Task { if await model.keepMine() { dismiss() } } }
                    .accessibilityIdentifier("memory.editor.keepMine")
                Button("Use Theirs", role: .destructive) { model.adoptTheirs() }
                    .accessibilityIdentifier("memory.editor.useTheirs")
                Button("Cancel", role: .cancel) {}
            } else {
                Button("Copy My Text") { UIPasteboard.general.string = model.text }
                Button("Close", role: .cancel) { dismiss() }
            }
        } message: {
            Text(conflictMessage)
        }
        .alert(
            "Memory not saved",
            isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.error ?? "")
        }
        .accessibilityIdentifier("memory.editor")
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            if let problem = model.problem, model.hasChanges || model.isOverBudget {
                Label(problem, systemImage: "exclamationmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("memory.editor.problem")
            }
            Text("\(model.projectedUsage.used.formatted()) of \(model.projectedUsage.limit.formatted()) characters of \(model.file.fileName)")
                .font(.footnote)
                .foregroundStyle(model.isOverBudget ? .red : .secondary)
                .accessibilityIdentifier("memory.editor.count")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.Spacing.m)
        .background(.bar)
    }

    private var conflictMessage: String {
        guard let theirs = model.conflict?.theirs else {
            return "\(agentTitle) no longer has this memory. It was deleted or rewritten elsewhere. Your text was not saved."
        }
        let preview = theirs.text.count > 280 ? String(theirs.text.prefix(280)) + "…" : theirs.text
        return "It was changed since you opened it. Hermes now has:\n\n\(preview)\n\nKeep your version or use this one?"
    }
}
