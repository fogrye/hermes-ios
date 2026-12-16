import HermesWatchKit
import SwiftUI

struct HomeView: View {
    let model: WatchAppModel
    @State private var showSettings: Bool
    @State private var showAgents: Bool

    init(model: WatchAppModel) {
        self.model = model
        // Demo launches open their sheet on the first frame.
        _showSettings = State(initialValue: model.demoScreen == .settings || model.demoScreen == .settingsMore)
        _showAgents = State(initialValue: model.demoScreen == .agents)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 6) {
                WatchLargeTitle("Hermes")
                newChatButton
                    .padding(.top, 2)
                ForEach(model.recentChats) { chat in
                    ChatRow(chat: chat) { model.openChat(chat) }
                }
            }
            .padding(.horizontal, 8)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .refreshable { await model.refresh() }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { showSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel("Settings")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { showAgents = true } label: {
                    if let agent = model.newChatAgent {
                        AgentAvatarView(look: agent.look, size: 26)
                    } else {
                        Image(systemName: "person.crop.circle")
                    }
                }
                .accessibilityLabel("Agent for new chats")
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheet(model: model, scrollToEnd: model.demoScreen == .settingsMore)
        }
        .sheet(isPresented: $showAgents) { AgentsSheet(model: model) }
    }

    private var newChatButton: some View {
        Button { model.startNewVoiceChat(profile: nil) } label: {
            HStack(spacing: 10) {
                Image(systemName: "waveform")
                    .font(.system(size: 20, weight: .semibold))
                VStack(alignment: .leading, spacing: 0) {
                    Text("New chat").font(.system(size: 17, weight: .semibold))
                    if let agent = model.newChatAgent {
                        Text("with \(agent.title)")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(WatchTheme.onAmber.opacity(0.72))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(WatchTheme.onAmber)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 56, maxHeight: 56)
            .background(WatchTheme.amber, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct ChatRow: View {
    let chat: WatchChat
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                AgentAvatarView(look: chat.agent.look, size: 30, waitingDot: chat.waitingForYou, dotBorder: WatchTheme.cell)
                VStack(alignment: .leading, spacing: 1) {
                    FadingText(chat.title, font: .system(size: 17, weight: .medium))
                    if chat.waitingForYou {
                        Text("Waiting for you").font(.system(size: 14)).foregroundStyle(WatchTheme.yellow).lineLimit(1)
                    } else {
                        Text(subtitle).font(.system(size: 14)).foregroundStyle(WatchTheme.secondary).lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 12)
            .watchCell(height: 60)
        }
        .buttonStyle(.plain)
    }

    private var subtitle: String {
        guard let date = chat.lastActive else { return chat.agent.title }
        return "\(chat.agent.title) · \(Self.age(of: date))"
    }

    /// "now", "5m", "1h", "3d", "2w".
    private static func age(of date: Date) -> String {
        let seconds = max(0, Int(Date.now.timeIntervalSince(date)))
        switch seconds {
        case ..<60: return "now"
        case ..<3600: return "\(seconds / 60)m"
        case ..<86_400: return "\(seconds / 3600)h"
        case ..<604_800: return "\(seconds / 86_400)d"
        default: return "\(seconds / 604_800)w"
        }
    }
}
