import SwiftUI

/// Creates the editor model once per pushed screen (the page re-evaluates its body often).
struct InstructionsEditorHost: View {
    @State private var editor: InstructionsEditorViewModel

    init(page: AgentPageViewModel) {
        _editor = State(initialValue: page.makeInstructionsEditor())
    }

    var body: some View {
        InstructionsEditorView(model: editor)
    }
}

/// Full-screen editor of an agent's instructions (SOUL.md): Save / Cancel, conflict-safe.
struct InstructionsEditorView: View {
    @Bindable var model: InstructionsEditorViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var isConfirmingDiscard = false

    var body: some View {
        TextEditor(text: $model.text)
            .font(.body)
            .scrollContentBackground(.hidden)
            .padding(.horizontal, Theme.Spacing.m)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Instructions")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(true)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if model.hasChanges { isConfirmingDiscard = true } else { dismiss() }
                    }
                    .accessibilityIdentifier("instructions.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    if model.isSaving {
                        ProgressView()
                    } else {
                        Button("Save") { Task { if await model.save() { dismiss() } } }
                            .disabled(!model.hasChanges)
                            .accessibilityIdentifier("instructions.save")
                    }
                }
            }
            .task { await model.refresh() }
            .confirmationDialog("Discard your changes?", isPresented: $isConfirmingDiscard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { dismiss() }
                Button("Keep Editing", role: .cancel) {}
            }
            .alert(
                "Instructions changed elsewhere",
                isPresented: Binding(get: { model.conflict != nil }, set: { if !$0 { model.conflict = nil } })
            ) {
                Button("Keep Mine") { Task { if await model.overwrite() { dismiss() } } }
                    .accessibilityIdentifier("instructions.keepMine")
                Button("Use Theirs", role: .destructive) { model.adoptServerText() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("These instructions were saved somewhere else since you opened them. Keep your version or use the one on Hermes?")
            }
            .alert(
                "Instructions not saved",
                isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.error ?? "")
            }
            .accessibilityIdentifier("instructions.editor")
    }
}
