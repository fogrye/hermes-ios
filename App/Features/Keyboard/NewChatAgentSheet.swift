import HermesCore
import SwiftUI

/// ⇧⌘N: the agents a new chat can start with, Hermes first, then the others as the Bots tab orders them.
struct NewChatAgentSheet: View {
    let agents: [BotProfile]
    let pick: (BotProfile) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(agents) { bot in
                Button {
                    dismiss()
                    pick(bot)
                } label: {
                    Text(bot.title).foregroundStyle(.primary)
                }
                .accessibilityIdentifier("newChatAgent.\(bot.name)")
            }
            .navigationTitle("New Chat with…")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// Hermes first, then the other agents as the Bots tab orders them.
    static func ordered(_ bots: [BotProfile]) -> [BotProfile] {
        let defaultAgent = bots.first(where: \.isDefault) ?? BotProfile(name: "default", isDefault: true)
        return [defaultAgent] + BotsViewModel.sorted(bots.filter { !$0.isDefault })
    }
}
