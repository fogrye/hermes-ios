import HermesWatchKit
import SwiftUI

/// "New chats with": picks the agent new voice chats start with.
struct AgentsSheet: View {
    let model: WatchAppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 6) {
                    WatchLargeTitle("New chats with")
                    AgentChoiceRows(model: model) { dismiss() }
                }
                .padding(.horizontal, 8)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .containerBackground(.black, for: .navigation)
            .toolbar { CloseToolbarButton { dismiss() } }
        }
    }
}
