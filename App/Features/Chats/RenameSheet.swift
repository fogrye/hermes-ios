import HermesCore
import SwiftUI

/// "Rename session": an empty field clears the title.
struct RenameSheet: View {
    var session: SessionSummary
    var onSave: (String) -> Void

    @State private var title: String
    @FocusState private var isFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(session: SessionSummary, onSave: @escaping (String) -> Void) {
        self.session = session
        self.onSave = onSave
        _title = State(initialValue: session.title ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(SessionSummary.untitledTitle, text: $title)
                        .focused($isFocused)
                        .submitLabel(.done)
                        .onSubmit(save)
                        .accessibilityIdentifier("rename.field")
                } footer: {
                    Text("Leave empty to clear.")
                }
            }
            .navigationTitle("Rename session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .accessibilityIdentifier("rename.save")
                }
            }
            .onAppear { isFocused = true }
        }
        .presentationDetents([.medium])
    }

    private func save() {
        onSave(title)
        dismiss()
    }
}
