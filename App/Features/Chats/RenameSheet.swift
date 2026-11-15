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
            VStack(alignment: .leading, spacing: 6) {
                GraphiteCard {
                    HStack(spacing: 8) {
                        TextField(SessionSummary.untitledTitle, text: $title)
                            .font(.body)
                            .focused($isFocused)
                            .submitLabel(.done)
                            .onSubmit(save)
                            .accessibilityIdentifier("rename.field")
                        if !title.isEmpty {
                            Button { title = "" } label: {
                                Image(systemName: "xmark.circle.fill").font(.system(size: 18))
                                    .foregroundStyle(Theme.segmentSelected, Theme.ink3)
                                    .frame(width: 36, height: 36).contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Clear")
                        }
                    }
                    .padding(.leading, 14).padding(.trailing, 8)
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                }
                Text("Leave empty to clear. Hermes then names the chat from its first message.")
                    .font(.footnote).lineSpacing(1).foregroundStyle(Theme.ink3).padding(.horizontal, 4)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.top, 4)
            .navigationTitle("Rename session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    GraphiteSheetAction(title: "Save", action: save)
                        .accessibilityIdentifier("rename.save")
                }
            }
            .onAppear { isFocused = true }
        }
        .tint(Theme.ink)
        .presentationDetents([.height(236)])
    }

    private func save() {
        onSave(title)
        dismiss()
    }
}
