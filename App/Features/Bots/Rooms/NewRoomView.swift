import HermesCore
import SwiftUI

/// "New Group Chat": a name and two to six bots.
struct NewRoomView: View {
    @Bindable var model: NewRoomViewModel

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(model.suggestedName.isEmpty ? "Name" : model.suggestedName, text: $model.name)
                        .submitLabel(.done)
                        .accessibilityIdentifier("newRoom.name")
                } header: {
                    Text("Name")
                }
                Section {
                    ForEach(model.candidates) { bot in
                        botRow(bot)
                    }
                } header: {
                    Text("Bots")
                } footer: {
                    Text(model.membersHint).accessibilityIdentifier("newRoom.hint")
                }
            }
            .navigationTitle("New Group Chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.accessibilityIdentifier("newRoom.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        Task { if await model.create() { dismiss() } }
                    }
                    .disabled(!model.canCreate)
                    .accessibilityIdentifier("newRoom.create")
                }
            }
            .toast($model.toast)
            .interactiveDismissDisabled(model.isCreating)
        }
        .accessibilityIdentifier("newRoom.sheet")
    }

    private func botRow(_ bot: BotProfile) -> some View {
        Button { model.toggle(bot) } label: {
            HStack(spacing: Theme.Spacing.m) {
                AvatarView(name: bot.title, image: model.bots.avatar(for: bot), look: AvatarLook(bot), size: 36)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                    Text(bot.title).font(.body).foregroundStyle(.primary)
                    Text("@\(RoomMemberDraft.handle(forProfile: bot.name))").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: model.isPicked(bot) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(model.isPicked(bot) ? Color.accentColor : Color.secondary)
                    .imageScale(.large)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!model.canToggle(bot))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(model.isPicked(bot) ? .isSelected : [])
        .accessibilityIdentifier("newRoom.bot.\(bot.name)")
    }
}
