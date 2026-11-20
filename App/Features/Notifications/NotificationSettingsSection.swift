import HermesCore
import SwiftUI
import UIKit

extension EnvironmentValues {
    /// The session's notification registry (what the server's plugin offers and where iOS stands); `nil` outside a session.
    @Entry var notificationRegistry: NotificationRegistry?
}

/// Settings → Notifications: where iOS and the server stand, and one switch per kind of notification. The status row keeps
/// two fixed lines from the first frame (the last answer is remembered per server), so an answer arriving changes words and
/// nothing else.
struct NotificationSettingsGroup: View {
    @Bindable var preferences: Preferences
    @Environment(\.notificationRegistry) private var registry
    @Environment(\.graphiteRowHeight) private var rowHeight
    @Environment(\.openURL) private var openURL

    var body: some View {
        GraphiteGroup(
            title: "Notifications",
            footer: "Nothing is sent for the chat you have open. A switch only changes what this iPhone is sent."
        ) {
            statusRow
            switchRow("Needs Your Input", isOn: $preferences.notifyNeedsInput, id: "settings.notifications.needsInput")
            switchRow("Finished Replies", isOn: $preferences.notifyFinished, id: "settings.notifications.finished")
            switchRow("Messages from Other Devices", isOn: $preferences.notifyOtherClient, id: "settings.notifications.otherClient")
            switchRow("Scheduled Jobs", isOn: $preferences.notifySchedule, id: "settings.notifications.schedule")
        }
        .onChange(of: preferences.notificationEvents) { _, _ in registry?.preferencesChanged() }
        .task { await registry?.refresh() }
    }

    private var availability: NotificationAvailabilityState {
        NotificationAvailabilityState(
            availability: registry?.availability ?? .unavailable, permission: registry?.permission ?? .notDetermined
        )
    }

    private var statusRow: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Notifications").font(.callout).foregroundStyle(Theme.ink)
                Text(availability.text).font(.caption).foregroundStyle(Theme.ink3).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let action = availability.action {
                Button(action.title) { perform(action) }
                    .buttonStyle(.graphite(.fill, height: 32))
                    .accessibilityIdentifier(action.identifier)
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.notifications.status")
    }

    private func switchRow(_ title: String, isOn: Binding<Bool>, id: String) -> some View {
        Toggle(title, isOn: isOn)
            .toggleStyle(GraphiteToggleStyle())
            .disabled(!availability.switchesWork)
            .opacity(availability.switchesWork ? 1 : 0.45)
            .accessibilityIdentifier(id)
    }

    private func perform(_ action: NotificationAvailabilityState.Action) {
        switch action {
        case .turnOn:
            Task { await registry?.requestPermission() }
        case .openSettings:
            if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
        }
    }
}

/// What the status row shows and offers for a combination of server and permission.
struct NotificationAvailabilityState: Equatable {
    enum Action: Equatable {
        case turnOn, openSettings

        var title: String {
            switch self {
            case .turnOn: "Turn On"
            case .openSettings: "Open Settings"
            }
        }

        var identifier: String {
            switch self {
            case .turnOn: "settings.notifications.turnOn"
            case .openSettings: "settings.notifications.openSettings"
            }
        }
    }

    var availability: NotificationAvailability
    var permission: NotificationPermission

    var text: String { availability.settingsText(permission: permission) }

    /// The switches work once the server can send; whether iOS allows the notifications is the status row's business.
    var switchesWork: Bool { availability.isReady }

    var action: Action? {
        guard availability.isReady else { return nil }
        switch permission {
        case .notDetermined: return .turnOn
        case .denied: return .openSettings
        case .allowed: return nil
        }
    }
}
