import HermesWatchKit
import SwiftUI

/// Settings: what new chats start with, how replies are spoken, approving by voice.
struct SettingsSheet: View {
    let model: WatchAppModel
    /// Demo (`settingsMore`): open scrolled to the last row.
    var scrollToEnd = false
    @Environment(\.dismiss) private var dismiss

    private enum Destination: Hashable { case agent, model, spoken, voice, speed }

    private static let lastRow = "approveByVoice"

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 6) {
                        WatchLargeTitle("Settings")
                        Text("New chats")
                            .font(.system(size: 14))
                            .foregroundStyle(WatchTheme.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                        agentCell
                        modelCell
                        valueCell("Spoken Replies", value: spokenRepliesTitle, destination: .spoken)
                        valueCell("Voice", value: voiceTitle, destination: .voice)
                        valueCell("Speaking Speed", value: speedTitle, destination: .speed)
                        approveCell.id(Self.lastRow)
                    }
                    .padding(.horizontal, 8)
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
                .containerBackground(.black, for: .navigation)
                .onAppear {
                    if scrollToEnd { proxy.scrollTo(Self.lastRow, anchor: .bottom) }
                }
            }
            .toolbar { CloseToolbarButton { dismiss() } }
            .navigationDestination(for: Destination.self) { destination in
                picker(for: destination)
            }
        }
    }

    // MARK: Cells

    private var agentCell: some View {
        NavigationLink(value: Destination.agent) {
            HStack(spacing: 10) {
                if let agent = model.newChatAgent {
                    AgentAvatarView(look: agent.look, size: 30, dotBorder: WatchTheme.cell)
                }
                VStack(alignment: .leading, spacing: 1) {
                    FadingText("Agent", font: .system(size: 17, weight: .medium))
                    FadingText(model.newChatAgent?.title ?? "", font: .system(size: 15), color: WatchTheme.secondary)
                }
            }
            .padding(.horizontal, 12)
            .watchCell(height: 60)
        }
        .buttonStyle(.plain)
    }

    private var modelCell: some View {
        NavigationLink(value: Destination.model) {
            VStack(alignment: .leading, spacing: 1) {
                FadingText("Model", font: .system(size: 17, weight: .medium))
                if let id = model.settings.newChatModel {
                    FadingText(id, font: .system(size: 13, design: .monospaced), color: WatchTheme.secondary)
                } else {
                    FadingText("Agent default", font: .system(size: 13), color: WatchTheme.secondary)
                }
            }
            .padding(.horizontal, 14)
            .watchCell(height: 60)
        }
        .buttonStyle(.plain)
    }

    private func valueCell(_ title: String, value: String, destination: Destination) -> some View {
        NavigationLink(value: destination) {
            VStack(alignment: .leading, spacing: 1) {
                FadingText(title, font: .system(size: 17, weight: .medium))
                FadingText(value, font: .system(size: 15), color: WatchTheme.secondary)
            }
            .padding(.horizontal, 14)
            .watchCell(height: 60)
        }
        .buttonStyle(.plain)
    }

    private var approveCell: some View {
        Toggle(
            isOn: Binding(get: { model.settings.approveByVoice }, set: { model.setApproveByVoice($0) })
        ) {
            Text("Approve by Voice").font(.system(size: 17, weight: .medium)).foregroundStyle(WatchTheme.text)
        }
        .tint(WatchTheme.amber)
        .padding(.horizontal, 14)
        .watchCell(height: 56)
    }

    // MARK: Values

    private var spokenRepliesTitle: String { Self.title(model.settings.spokenReplies) }

    private var speedTitle: String { Self.title(model.settings.speakingSpeed) }

    private var voiceTitle: String {
        let id = model.settings.voiceIdentifier
        return model.voices.first { $0.identifier == id }?.name ?? "System voice"
    }

    private static func title(_ value: WatchSpokenReplies) -> String {
        switch value {
        case .thisWatch: "This Watch"
        case .off: "Off"
        }
    }

    private static func title(_ value: WatchSpeakingSpeed) -> String {
        switch value {
        case .slower: "Slower"
        case .normal: "Normal"
        case .faster: "Faster"
        }
    }

    // MARK: Pushed pickers (Back, no title)

    @ViewBuilder private func picker(for destination: Destination) -> some View {
        switch destination {
        case .agent:
            PickerScreen { pop in AgentChoiceRows(model: model, onPick: pop) }
        case .model:
            PickerScreen { pop in
                ChoiceRow(title: "Agent default", selected: model.settings.newChatModel == nil) {
                    model.setNewChatModel(nil)
                    pop()
                }
                ForEach(model.models, id: \.self) { id in
                    ChoiceRow(title: id, mono: true, selected: model.settings.newChatModel == id) {
                        model.setNewChatModel(id)
                        pop()
                    }
                }
            }
        case .spoken:
            PickerScreen { pop in
                ForEach(WatchSpokenReplies.allCases, id: \.self) { option in
                    ChoiceRow(title: Self.title(option), selected: model.settings.spokenReplies == option) {
                        model.setSpokenReplies(option)
                        pop()
                    }
                }
            }
        case .voice:
            PickerScreen { pop in
                ForEach(model.voices) { voice in
                    ChoiceRow(title: voice.name, selected: model.settings.voiceIdentifier == voice.identifier) {
                        model.setVoice(voice.identifier)
                        pop()
                    }
                }
            }
        case .speed:
            PickerScreen { pop in
                ForEach(WatchSpeakingSpeed.allCases, id: \.self) { option in
                    ChoiceRow(title: Self.title(option), selected: model.settings.speakingSpeed == option) {
                        model.setSpeakingSpeed(option)
                        pop()
                    }
                }
            }
        }
    }
}

/// A pushed picker: solid checkmark rows, the system Back button, no title.
private struct PickerScreen<Rows: View>: View {
    @Environment(\.dismiss) private var dismiss
    @ViewBuilder var rows: (_ pop: @escaping () -> Void) -> Rows

    var body: some View {
        ScrollView {
            VStack(spacing: 6) { rows { dismiss() } }
                .padding(.horizontal, 8)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .containerBackground(.black, for: .navigation)
        .navigationBarTitleDisplayMode(.inline)
    }
}
