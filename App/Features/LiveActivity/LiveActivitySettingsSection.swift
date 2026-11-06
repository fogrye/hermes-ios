import ActivityKit
import SwiftUI

/// Settings → Live Activities: the switch, and what the activity can and cannot do.
struct LiveActivitySettingsSection: View {
    @Bindable var preferences: Preferences
    @State private var systemAllows = ActivityAuthorizationInfo().areActivitiesEnabled
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Section {
            Toggle("Show running chats", isOn: $preferences.liveActivitiesEnabled)
                .accessibilityIdentifier("settings.liveActivities")
        } header: {
            Text("Live Activities")
        } footer: {
            Text(footer)
        }
        // The user may switch Live Activities off in the iOS Settings app and come back.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { systemAllows = ActivityAuthorizationInfo().areActivitiesEnabled }
        }
    }

    private var footer: String {
        if !systemAllows {
            return "Live Activities are off for Hermes in the iOS Settings app."
        }
        return "A chat that is working shows on the Lock Screen and in the Dynamic Island, and asks for approvals there. "
            + "It updates while Hermes is open or just left; the Lock Screen offers Deny and Allow Once for plain commands, "
            + "everything else opens the chat."
    }
}
