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
        .background(Theme.ground)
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
            "Memory removed",
            isPresented: Binding(get: { model.conflict != nil && model.conflict?.theirs == nil }, set: { if !$0 { model.conflict = nil } })
        ) {
            Button("Copy My Text") { UIPasteboard.general.string = model.text }
            Button("Close", role: .cancel) { dismiss() }
        } message: {
            Text(conflictMessage)
        }
        .sheet(
            isPresented: Binding(get: { model.conflict?.theirs != nil }, set: { if !$0 { model.conflict = nil } })
        ) {
            conflictSheet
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

    /// "This note changed elsewhere": the two versions as cards, Keep Mine / Use Theirs, Copy My Text.
    private var conflictSheet: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m + 2) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text("This note changed elsewhere").font(.system(.headline, weight: .semibold))
                Text(conflictMessage).font(.subheadline).foregroundStyle(Theme.ink2)
            }
            VStack(spacing: Theme.Spacing.s) {
                versionCard("YOURS", model.text, selected: true)
                versionCard("THEIRS", model.conflict?.theirs?.text ?? "", selected: false)
            }
            Spacer(minLength: 0)
            HStack(spacing: Theme.Spacing.s) {
                Button("Keep Mine") { Task { if await model.keepMine() { dismiss() } } }
                    .buttonStyle(.graphite(.ink))
                    .accessibilityIdentifier("memory.editor.keepMine")
                Button("Use Theirs") { model.adoptTheirs() }
                    .buttonStyle(.graphite(.fill))
                    .accessibilityIdentifier("memory.editor.useTheirs")
            }
            Button("Copy My Text") { UIPasteboard.general.string = model.text }
                .font(.subheadline.weight(.medium))
                .tint(Theme.signalInk)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.top, Theme.Spacing.xl)
        .padding(.bottom, Theme.Spacing.l)
        .background(Theme.ground)
        .presentationDetents([.height(440), .large])
        .presentationDragIndicator(.visible)
    }

    private func versionCard(_ title: String, _ text: String, selected: Bool) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs + 2) {
            Text(title).font(Font.meta(.caption2)).foregroundStyle(Theme.ink2)
            Text(text).font(.subheadline).lineLimit(5).fadeTruncation()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.Spacing.m + 2)
        .padding(.vertical, Theme.Spacing.m)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(selected ? Theme.ink : Theme.hairline, lineWidth: selected ? 1.5 : 1)
        )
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
                .font(Font.meta(.footnote))
                .foregroundStyle(model.isOverBudget ? AnyShapeStyle(Color.red) : AnyShapeStyle(Theme.ink3))
                .accessibilityIdentifier("memory.editor.count")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.Spacing.m)
        .background(.bar)
    }

    private var conflictMessage: String {
        guard model.conflict?.theirs != nil else {
            return "\(agentTitle) no longer has this memory. It was deleted or rewritten elsewhere. Your text was not saved."
        }
        return "\(agentTitle) updated it while you were editing. Pick which version to keep."
    }
}
