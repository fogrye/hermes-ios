import HermesCore
import SwiftUI

/// "New Group Chat": a name and two to six bots. Portrait stacks the name over the bots; landscape (a compact height) puts
/// the name and the count on the left and the bots in two columns on the right.
struct NewRoomView: View {
    @Bindable var model: NewRoomViewModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var isWide: Bool { verticalSizeClass == .compact }

    var body: some View {
        NavigationStack {
            ScrollView {
                if isWide { wideBody } else { tallBody }
            }
            .background(Theme.ground)
            .navigationTitle("New Group Chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.accessibilityIdentifier("newRoom.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    GraphiteSheetAction(title: "Create") {
                        Task { if await model.create() { dismiss() } }
                    }
                    .disabled(!model.canCreate)
                    .accessibilityIdentifier("newRoom.create")
                }
            }
            .toast($model.toast)
            .interactiveDismissDisabled(model.isCreating)
        }
        .tint(Theme.ink)
        .accessibilityIdentifier("newRoom.sheet")
    }

    // MARK: Layouts

    private var tallBody: some View {
        VStack(alignment: .leading, spacing: 20) {
            nameField(height: 50)
            VStack(alignment: .leading, spacing: 6) {
                botsHeader
                GraphiteCard { ForEach(model.candidates) { botRow($0, avatar: 36, minHeight: 58) } }
                Text(footer).font(.footnote).lineSpacing(1).foregroundStyle(Theme.ink3).padding(.horizontal, 4)
                    .accessibilityIdentifier("newRoom.hint")
            }
        }
        .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 16)
    }

    private var wideBody: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                nameField(height: 46)
                Text("Leave empty to use the members’ names.").font(.footnote).foregroundStyle(Theme.ink3).padding(.horizontal, 4)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(model.picked.count)").font(.system(size: 28, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.ink).monospacedDigit()
                    Text("of \(NewRoomViewModel.minMembers)–\(NewRoomViewModel.maxMembers) bots picked")
                        .font(.footnote).foregroundStyle(Theme.ink3)
                }
                .padding(.horizontal, 4).padding(.top, 14)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("newRoom.hint")
            }
            .frame(width: 240)
            VStack(alignment: .leading, spacing: 6) {
                GraphiteHeader("Bots").padding(.horizontal, 4)
                GraphiteCard {
                    ForEach(pairs, id: \.first.id) { pair in
                        HStack(spacing: 0) {
                            botRow(pair.first, avatar: 32, minHeight: 54)
                            Rectangle().fill(Theme.hairline).frame(width: 0.5)
                            if let second = pair.second {
                                botRow(second, avatar: 32, minHeight: 54)
                            } else {
                                Color.clear.frame(maxWidth: .infinity)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 16)
    }

    private var pairs: [(first: BotProfile, second: BotProfile?)] {
        let all = model.candidates
        return stride(from: 0, to: all.count, by: 2).map { (all[$0], $0 + 1 < all.count ? all[$0 + 1] : nil) }
    }

    // MARK: Pieces

    private func nameField(height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            GraphiteHeader("Name").padding(.horizontal, 4)
            GraphiteFieldCard(height: height) {
                TextField(model.suggestedName.isEmpty ? "Name" : model.suggestedName, text: $model.name)
                    .font(.callout)
                    .submitLabel(.done)
                    .accessibilityIdentifier("newRoom.name")
            }
        }
    }

    private var botsHeader: some View {
        HStack {
            GraphiteHeader("Bots")
            Spacer(minLength: 0)
            Text("\(model.picked.count) of \(NewRoomViewModel.maxMembers)").graphiteMeta(.caption).monospacedDigit()
        }
        .padding(.horizontal, 4)
    }

    /// "2 bots. Add up to four more."
    private var footer: String {
        let count = model.picked.count
        guard count >= NewRoomViewModel.minMembers else { return model.membersHint }
        let left = NewRoomViewModel.maxMembers - count
        guard left > 0 else { return "\(count) bots. The group is full." }
        let words = NumberFormatter()
        words.numberStyle = .spellOut
        return "\(count) bots. Add up to \(words.string(from: NSNumber(value: left)) ?? "\(left)") more."
    }

    private func botRow(_ bot: BotProfile, avatar: CGFloat, minHeight: CGFloat) -> some View {
        let isPicked = model.isPicked(bot)
        return Button { model.toggle(bot) } label: {
            HStack(spacing: avatar > 32 ? 12 : 10) {
                AvatarView(name: bot.title, image: model.bots.avatar(for: bot), look: AvatarLook(bot), size: avatar)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(bot.title).font(avatar > 32 ? .callout : .subheadline).foregroundStyle(Theme.ink)
                        .lineLimit(1).fadeTruncation()
                    Text("@\(RoomMemberDraft.handle(forProfile: bot.name))")
                        .font(Font.meta(avatar > 32 ? .caption : .caption2)).foregroundStyle(Theme.ink3)
                        .lineLimit(1).fadeTruncation()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                GraphiteCheck(isOn: isPicked, size: avatar > 32 ? 22 : 20)
            }
            .padding(.horizontal, avatar > 32 ? 14 : 12).padding(.vertical, avatar > 32 ? 8 : 6)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!model.canToggle(bot))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .accessibilityIdentifier("newRoom.bot.\(bot.name)")
    }
}
