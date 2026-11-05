import HermesCore
import SwiftUI

/// Settings tab: account and server facts, chat preferences, about, sign out.
///
/// Every row exists from the first frame: values that are still on their way show as redacted placeholders of the same
/// size and are replaced in place, so nothing is inserted above or below what the reader sees.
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
                row("Provider", model.providerName, placeholder: "provider")
                LabeledContent("Gateway") {
                    Text(model.serverURL)
                        .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
                        .textSelection(.enabled)
                }
                row("Hermes version", model.hermesVersion, placeholder: "0.00.0")
                LabeledContent("Connection") {
                    HStack(spacing: Theme.Spacing.s) {
                        Circle().fill(connectionColor).frame(width: 8, height: 8)
                        Text(connectionText)
                    }
                    .accessibilityElement(children: .combine)
                }
            }

            Section {
                Button { model.isPickingDefaultModel = true } label: {
                    LabeledContent("Default model") {
                        HStack(spacing: Theme.Spacing.xs) {
                            if let title = model.defaultModelTitle {
                                Text(title)
                            } else if model.hasLoaded {
                                Text("—")
                            } else {
                                Text("model name").redacted(reason: .placeholder)
                            }
                            if model.isSavingDefaultModel {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.isSavingDefaultModel)
                .accessibilityIdentifier("settings.defaultModel")
                row("Provider", model.modelProvider, placeholder: "provider")
                row("Context length", model.contextLength, placeholder: "1,000,000 tokens")
            } header: {
                Text("Model")
            } footer: {
                Text("Used for new chats. Change a single chat's model from its composer.")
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
        // The session already loaded these when it started; this only refreshes values older than half a minute.
        .task { await model.revalidate() }
        .refreshable { await model.load() }
        .animation(.easeOut(duration: 0.2), value: model.hasLoaded)
        .confirmationDialog("Sign out of Hermes?", isPresented: $model.isConfirmingSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { Task { await model.confirmSignOut() } }
                .accessibilityIdentifier("settings.signOut.confirm")
        } message: {
            Text("You'll need to sign in again to use \(model.serverURL).")
        }
        .sheet(isPresented: $model.isPickingDefaultModel) {
            ModelPickerSheet(
                mode: .defaultModel, catalog: model.catalog, profile: nil, current: model.defaultModelSelection,
                filter: model.filter,
                onPick: { selection in Task { await model.pickDefaultModel(selection) } }
            )
        }
        .alert(
            "Change the default model?",
            isPresented: Binding(
                get: { model.defaultModelConfirmation != nil },
                set: { if !$0 { model.defaultModelConfirmation = nil } }
            ),
            presenting: model.defaultModelConfirmation
        ) { _ in
            Button("Use model") { Task { await model.confirmDefaultModel() } }
                .accessibilityIdentifier("settings.defaultModel.confirm")
            Button("Cancel", role: .cancel) {}
        } message: { confirmation in
            Text(confirmation.message)
        }
        .alert(
            "Default model not changed",
            isPresented: Binding(
                get: { model.defaultModelError != nil },
                set: { if !$0 { model.defaultModelError = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.defaultModelError ?? "")
        }
    }

    /// A value row: the value, a placeholder while the first load is out, "—" when the server had none.
    private func row(_ title: String, _ value: String?, placeholder: String) -> some View {
        LabeledContent(title) {
            if let value {
                Text(value)
            } else if model.hasLoaded {
                Text("—").foregroundStyle(.secondary)
            } else {
                Text(placeholder).redacted(reason: .placeholder)
            }
        }
    }

    private var accountHeader: some View {
        HStack(spacing: Theme.Spacing.m) {
            if model.isIdentityKnown {
                AvatarView(name: model.accountName, image: nil, color: nil, size: avatarSize)
            } else {
                Circle().fill(.quaternary).frame(width: avatarSize, height: avatarSize)
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                if model.isIdentityKnown {
                    Text(model.accountName).font(.headline)
                    if let detail = model.accountDetail, detail != model.accountName {
                        Text(detail).font(.subheadline).foregroundStyle(.secondary)
                    }
                } else {
                    Text("Signed-in account").font(.headline).redacted(reason: .placeholder)
                    Text("account@example.com").font(.subheadline).redacted(reason: .placeholder)
                }
            }
        }
        .frame(minHeight: avatarSize)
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
