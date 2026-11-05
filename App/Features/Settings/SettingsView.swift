import HermesCore
import SwiftUI

/// Settings tab: account and server facts, chat preferences, about, sign out.
struct SettingsView: View {
    @Bindable var model: SettingsViewModel
    var connectionState: GatewayConnectionState

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .headline) private var avatarSize = 44

    var body: some View {
        @Bindable var preferences = model.preferences
        Form {
            Section("Account") {
                accountHeader
                if let provider = model.providerName {
                    LabeledContent("Provider", value: provider)
                }
                LabeledContent("Gateway") {
                    Text(model.serverURL)
                        .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
                        .textSelection(.enabled)
                }
                if let version = model.hermesVersion {
                    LabeledContent("Hermes version", value: version)
                }
                LabeledContent("Connection") {
                    HStack(spacing: Theme.Spacing.s) {
                        Circle().fill(connectionColor).frame(width: 8, height: 8)
                        Text(connectionText)
                    }
                    .accessibilityElement(children: .combine)
                }
            }

            if model.modelName != nil {
                Section("Model") {
                    if let name = model.modelName { LabeledContent("Model", value: name) }
                    if let provider = model.modelProvider { LabeledContent("Provider", value: provider) }
                    if let context = model.contextLength { LabeledContent("Context length", value: context) }
                }
            }

            Section("Chat") {
                Toggle("Show reasoning", isOn: $preferences.showReasoning)
                Toggle("Show tool activity", isOn: $preferences.showToolActivity)
                Picker("Dictation engine", selection: $preferences.dictationEngine) {
                    ForEach(DictationEngine.allCases) { engine in
                        Text(engine.title).tag(engine)
                    }
                }
            }

            Section("About") {
                LabeledContent("Version", value: Self.appVersion)
            }

            Section {
                Button("Sign out", role: .destructive) { model.requestSignOut() }
                    .frame(maxWidth: .infinity)
                    .disabled(model.isSigningOut)
                    .accessibilityIdentifier("settings.signOut")
            }
        }
        .navigationTitle("Settings")
        .task { await model.load() }
        .refreshable { await model.load() }
        .confirmationDialog("Sign out of Hermes?", isPresented: $model.isConfirmingSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { Task { await model.confirmSignOut() } }
                .accessibilityIdentifier("settings.signOut.confirm")
        } message: {
            Text("You'll need to sign in again to use \(model.serverURL).")
        }
    }

    private var accountHeader: some View {
        HStack(spacing: Theme.Spacing.m) {
            AvatarView(name: model.accountName, image: nil, color: nil, size: avatarSize)
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(model.accountName).font(.headline)
                if let detail = model.accountDetail, detail != model.accountName {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
        .accessibilityElement(children: .combine)
    }

    private var connectionText: String {
        switch connectionState {
        case .connected: "Connected"
        case .connecting: "Connecting…"
        case .reconnecting: "Reconnecting…"
        case .disconnected: "Offline"
        case .failed: "Sign-in required"
        }
    }

    private var connectionColor: Color {
        switch connectionState {
        case .connected: .green
        case .connecting, .reconnecting: .orange
        case .disconnected: .secondary
        case .failed: .red
        }
    }

    private static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }
}
