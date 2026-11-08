import ActivityKit
import SwiftUI

/// Settings → Live Activities: the switch, and what the activity can and cannot do.
struct LiveActivitySettingsSection: View {
    @Bindable var preferences: Preferences
    @State private var systemAllows = ActivityAuthorizationInfo().areActivitiesEnabled
    @State private var isShowingDetails = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Section {
            Toggle("Show Running Chats", isOn: $preferences.liveActivitiesEnabled)
                .accessibilityIdentifier("settings.liveActivities")
        } header: {
            Text("Live Activities")
        } footer: {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text(
                    systemAllows
                        ? "Shows working chats on the Lock Screen and in the Dynamic Island."
                        : "Off for Hermes in the iOS Settings app."
                )
                Button("Learn More") { isShowingDetails = true }
                    .accessibilityIdentifier("settings.liveActivities.learnMore")
            }
        }
        // The user may switch Live Activities off in the iOS Settings app and come back.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { systemAllows = ActivityAuthorizationInfo().areActivitiesEnabled }
        }
        .alert("Live Activities", isPresented: $isShowingDetails) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(
                "A chat's Live Activity updates while Hermes is open or just left, then pauses until you return. "
                    + "It asks for approvals too: the Lock Screen offers Deny and Allow Once for plain commands; "
                    + "anything else opens the chat."
            )
        }
    }
}
