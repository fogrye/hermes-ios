import ActivityKit
import SwiftUI

/// Settings → Chat → Live Activities: the switch (a row of the Chat card). When iOS has Live Activities off for Hermes the
/// row says so under its title.
struct LiveActivitySettingsSection: View {
    @Bindable var preferences: Preferences
    @State private var systemAllows = ActivityAuthorizationInfo().areActivitiesEnabled
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Toggle(isOn: $preferences.liveActivitiesEnabled) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Live Activities")
                if !systemAllows {
                    Text("Off for Hermes in the iOS Settings app").font(.caption).foregroundStyle(Theme.ink3)
                }
            }
        }
        .accessibilityIdentifier("settings.liveActivities")
        // The user may switch Live Activities off in the iOS Settings app and come back.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { systemAllows = ActivityAuthorizationInfo().areActivitiesEnabled }
        }
    }
}
