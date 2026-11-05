import HermesCore
import SwiftUI

/// Root of the Bots tab: Hermes profiles; tapping one opens its "Bot Chat".
struct BotsView: View {
    @Bindable var model: BotsViewModel
    /// Whether this tab is the selected one (the search field is shown again when it is selected).
    var isActive = true
    /// Opens the agent's settings page.
    var openAgent: (String) -> Void = { _ in }
    var setPinned: (BotProfile, Bool) -> Void = { _, _ in }
    var setHidden: (BotProfile, Bool) -> Void = { _, _ in }
    @Environment(\.newAgent) private var newAgent
    /// Row ages ("1h") refresh every minute.
    @State private var now = Date()

    var body: some View {
        content
            .animation(.easeOut(duration: 0.2), value: stateKey)
            .navigationTitle("Bots")
            .navigationBarTitleDisplayMode(.large)
            .lateSearchable(text: $model.searchText, prompt: "Search profiles...", isActive: isActive, settleKey: stateKey == 0 ? 0 : 1)
            // The session loaded the bots when it started; this retries a failed load and refreshes stale data silently.
            .task { await model.revalidate() }
            .minuteClock($now)
            .toast($model.toast)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { newAgent() } label: { Image(systemName: "plus") }
                        .accessibilityLabel("New Agent")
                        .accessibilityIdentifier("bots.new")
                }
            }
    }

    /// Which screen the tab shows; a change crossfades (skeleton → rows), the first appearance never animates.
    private var stateKey: Int {
        let bots = model.visibleBots
        if bots.isEmpty, model.loadState == .idle || model.loadState == .loading { return 0 }
        if case .failed = model.loadState, model.bots.isEmpty { return 1 }
        if bots.isEmpty { return 2 }
        return 3
    }

    @ViewBuilder private var content: some View {
        switch stateKey {
        case 0:
            List {
                ForEach(0..<6, id: \.self) { index in
                    SkeletonRow(titleWidth: [0.45, 0.6, 0.35][index % 3])
                        .padding(.vertical, Theme.Spacing.xs)
                }
            }
            .scrollDisabled(true)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel("Loading bots")
            .transition(.opacity)
        case 1:
            ContentUnavailableView {
                Label("Could not load bots", systemImage: "wifi.exclamationmark")
            } description: {
                Text("Check your connection and try again.")
            } actions: {
                Button("Try again") { Task { await model.refresh() } }
                    .buttonStyle(.glass)
            }
            .transition(.opacity)
        case 2:
            Group {
                if model.searchText.isEmpty {
                    ContentUnavailableView("No bots yet.", systemImage: "person.2")
                } else {
                    ContentUnavailableView.search(text: model.searchText)
                }
            }
            .transition(.opacity)
        default:
            let bots = model.visibleBots
            List(bots) { bot in
                NavigationLink(value: ChatTarget.bot(bot)) {
                    BotRow(bot: bot, avatar: model.avatar(for: bot), now: now)
                }
                .accessibilityIdentifier("bot.row.\(bot.name)")
                .contextMenu {
                    Button { openAgent(bot.name) } label: { Label("Agent Settings", systemImage: "slider.horizontal.3") }
                    Button { setPinned(bot, !(bot.meta?.pinned ?? false)) } label: {
                        (bot.meta?.pinned ?? false)
                            ? Label("Unpin", systemImage: "pin.slash") : Label("Pin", systemImage: "pin")
                    }
                    Button { setHidden(bot, true) } label: { Label("Hide from Bots", systemImage: "eye.slash") }
                }
            }
            .refreshable { await model.refresh() }
            .animation(.snappy, value: bots.map(\.name))
            .accessibilityIdentifier("bots.list")
            .transition(.opacity)
        }
    }
}
