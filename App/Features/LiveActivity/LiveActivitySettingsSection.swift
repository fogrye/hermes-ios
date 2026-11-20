import ActivityKit
import SwiftUI

extension EnvironmentValues {
    /// The session's Live Activity push registry (what the server's plugin offers); `nil` outside a signed-in session.
    @Entry var liveActivityPush: LiveActivityPushRegistry?
}

/// Settings → Chat → Live Activities: the switch (a row of the Chat card) and, under it, whether the server updates the
/// activity while the app is suspended. When iOS has Live Activities off for Hermes the switch's row says so.
struct LiveActivitySettingsSection: View {
    @Bindable var preferences: Preferences
    @State private var systemAllows = ActivityAuthorizationInfo().areActivitiesEnabled
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.liveActivityPush) private var push
    @Environment(\.graphiteRowHeight) private var rowHeight

    var body: some View {
        Group {
            Toggle(isOn: $preferences.liveActivitiesEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Live Activities")
                    if !systemAllows {
                        Text("Off for Hermes in the iOS Settings app").font(.caption).foregroundStyle(Theme.ink3)
                    }
                }
            }
            .accessibilityIdentifier("settings.liveActivities")
            backgroundUpdatesRow
        }
        // The user may switch Live Activities off in the iOS Settings app and come back.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { systemAllows = ActivityAuthorizationInfo().areActivitiesEnabled }
        }
    }

    /// "On (server)" when the server's plugin sends the activity's updates through APNs, so the Lock Screen follows a turn
    /// while the app is suspended; otherwise what is missing. Two fixed lines from the first frame (the last answer is
    /// remembered per server), so the answer arriving changes words and nothing else.
    private var backgroundUpdatesRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Background Updates").font(.callout).foregroundStyle(Theme.ink)
            Text(statusText).font(.caption).foregroundStyle(Theme.ink3).lineLimit(1)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.liveActivityPush")
    }

    private var statusText: String {
        guard preferences.liveActivitiesEnabled else { return "Off" }
        return (push?.availability ?? .unavailable).settingsText
    }
}
