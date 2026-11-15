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
            .font(.system(.subheadline, design: .monospaced))
            .lineSpacing(5)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .padding(.horizontal, 15)
            .background(Theme.ground)
            .navigationTitle("Instructions")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(true)
            // The floating tab bar would sit over the conflict alert in landscape; the editor is full screen anyway.
            .toolbarVisibility(.hidden, for: .tabBar)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    GraphiteTitle(title: "Instructions", subtitle: model.hasChanges ? "SOUL.md · edited" : "SOUL.md")
                }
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
                            .graphiteSaveCapsule()
                            .disabled(!model.hasChanges)
                            .accessibilityIdentifier("instructions.save")
                    }
                }
            }
            .fitsTitleView()
            .task { await model.refresh() }
            .confirmationDialog("Discard your changes?", isPresented: $isConfirmingDiscard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { dismiss() }
                Button("Keep Editing", role: .cancel) {}
            }
            .overlay { if model.conflict != nil { conflictAlert } }
            .animation(.easeOut(duration: 0.15), value: model.conflict != nil)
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

    /// The board's glass alert: a dimmed screen, a glass card, and three stacked capsules (Keep Mine ink, Use Theirs red, Cancel).
    private var conflictAlert: some View {
        ZStack {
            Color.black.opacity(0.22).ignoresSafeArea()
            VStack(spacing: 14) {
                VStack(spacing: 6) {
                    Text("Instructions changed elsewhere").font(.headline).foregroundStyle(Theme.ink)
                    Text("These instructions were saved somewhere else since you opened them. Keep your version or use the one on Hermes?")
                        .font(.subheadline).foregroundStyle(Theme.ink2)
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 6)
                VStack(spacing: 8) {
                    Button("Keep Mine") { Task { if await model.overwrite() { dismiss() } } }
                        .buttonStyle(AlertCapsuleStyle(fill: Theme.ink, label: Color(.systemBackground), weight: .semibold))
                        .accessibilityIdentifier("instructions.keepMine")
                    Button("Use Theirs") { model.adoptServerText() }
                        .buttonStyle(AlertCapsuleStyle(fill: Color.primary.opacity(0.06), label: Theme.dangerInk, weight: .medium))
                        .accessibilityIdentifier("instructions.useTheirs")
                    Button("Cancel") { model.conflict = nil }
                        .buttonStyle(AlertCapsuleStyle(fill: Color.primary.opacity(0.06), label: Theme.ink, weight: .medium))
                        .accessibilityIdentifier("instructions.conflictCancel")
                }
            }
            .padding(.horizontal, 18).padding(.top, 22).padding(.bottom, 16)
            .frame(maxWidth: 360)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
            .padding(.horizontal, 45)
        }
        .transition(.opacity)
        .accessibilityAddTraits(.isModal)
    }
}

private struct AlertCapsuleStyle: ButtonStyle {
    let fill: Color
    let label: Color
    let weight: Font.Weight

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.body, weight: weight))
            .foregroundStyle(label)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(fill, in: Capsule())
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Capsule())
    }
}
