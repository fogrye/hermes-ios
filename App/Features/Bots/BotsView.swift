import HermesCore
import SwiftUI

/// Root of the Bots tab: Hermes profiles; tapping one opens its "Bot Chat".
struct BotsView: View {
    @Bindable var model: BotsViewModel

    var body: some View {
        content
            .navigationTitle("Bots")
            .searchable(text: $model.searchText, prompt: "Search profiles...")
            .task { await model.loadIfNeeded() }
    }

    @ViewBuilder private var content: some View {
        let bots = model.visibleBots
        if bots.isEmpty, model.loadState == .idle || model.loadState == .loading {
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
        } else if case let .failed(message) = model.loadState, model.bots.isEmpty {
            ContentUnavailableView {
                Label(message, systemImage: "wifi.exclamationmark")
            } description: {
                Text("Check your connection and try again.")
            } actions: {
                Button("Try again") { Task { await model.refresh() } }
                    .buttonStyle(.glass)
            }
        } else if bots.isEmpty {
            if model.searchText.isEmpty {
                ContentUnavailableView("No bots yet.", systemImage: "person.2")
            } else {
                ContentUnavailableView.search(text: model.searchText)
            }
        } else {
            // Ages refresh every minute.
            TimelineView(.everyMinute) { timeline in
                List(bots) { bot in
                    NavigationLink(value: ChatTarget.bot(bot)) {
                        BotRow(bot: bot, avatar: model.avatar(for: bot), now: timeline.date)
                    }
                    .accessibilityIdentifier("bot.row.\(bot.name)")
                }
                .refreshable { await model.refresh() }
                .animation(.snappy, value: bots.map(\.name))
                .accessibilityIdentifier("bots.list")
            }
        }
    }
}
