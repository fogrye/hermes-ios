import HermesWatchKit
import SwiftUI

/// One line of text that fades out at the trailing edge instead of showing an ellipsis (the boards' 24 pt mask).
struct FadingText: View {
    var text: String
    var font: Font
    var color: Color

    init(_ text: String, font: Font, color: Color = WatchTheme.text) {
        self.text = text
        self.font = font
        self.color = color
    }

    var body: some View {
        Text(text)
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
            .fadeTruncation()
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    /// A solid list cell: #1C1C1F, radius 20. Never glass: everything that scrolls is solid.
    func watchCell(height: CGFloat) -> some View {
        frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
            .background(WatchTheme.cell, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// The large amber title of Home and the sheets (the boards place it under the toolbar row).
struct WatchLargeTitle: View {
    var text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        FadingText(text, font: .system(size: 20, weight: .semibold), color: WatchTheme.amber)
            .padding(.horizontal, 8)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Agent rows shared by the "New chats with" sheet and Settings › Agent: avatar, name, checkmark on the current agent.
struct AgentChoiceRows: View {
    let model: WatchAppModel
    var onPick: () -> Void

    var body: some View {
        let current = model.newChatAgent?.profile
        ForEach(model.agents) { agent in
            Button {
                model.setNewChatAgent(agent.profile)
                onPick()
            } label: {
                HStack(spacing: 10) {
                    AgentAvatarView(look: agent.look, size: 30, dotBorder: WatchTheme.cell)
                    FadingText(agent.title, font: .system(size: 17, weight: .medium))
                    if agent.profile == current {
                        Image(systemName: "checkmark").font(.system(size: 15, weight: .semibold)).foregroundStyle(WatchTheme.amber)
                    }
                }
                .padding(.horizontal, 12)
                .watchCell(height: 48)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(agent.profile == current ? .isSelected : [])
        }
    }
}

/// A checkmark row of a pushed picker.
struct ChoiceRow: View {
    var title: String
    var mono = false
    var selected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                FadingText(
                    title, font: mono ? .system(size: 15, weight: .regular, design: .monospaced) : .system(size: 17, weight: .medium)
                )
                if selected {
                    Image(systemName: "checkmark").font(.system(size: 15, weight: .semibold)).foregroundStyle(WatchTheme.amber)
                }
            }
            .padding(.horizontal, 14)
            .watchCell(height: 48)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The toolbar's Close button of a sheet.
struct CloseToolbarButton: ToolbarContent {
    var action: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(action: action) { Image(systemName: "xmark") }
                .accessibilityLabel("Close")
        }
    }
}
