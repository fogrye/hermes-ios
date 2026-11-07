import HermesCore
import HermesMarkdown
import SwiftUI

/// Settings tab: account, the agents (each configured on its own page), chat preferences, models, about, sign out.
///
/// Every row exists from the first frame: values that are still on their way show as redacted placeholders of the same
/// size and are replaced in place, so nothing is inserted above or below what the reader sees.
struct SettingsView: View {
    @Bindable var model: SettingsViewModel
    var bots: BotsViewModel
    var status: ConnectionStatus

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .headline) private var avatarSize = 44
    @Environment(\.newAgent) private var newAgent
    @Environment(\.openFiles) private var openFiles
    @Environment(\.filesStore) private var filesStore
    @AppStorage(HTMLNetworkChoices.defaultKey) private var htmlPreviewNetworkByDefault = false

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

            agentsSection

            Section {
                Toggle("Show reasoning", isOn: $preferences.showReasoning)
                Toggle("Show tool activity", isOn: $preferences.showToolActivity)
                Picker("Dictation engine", selection: $preferences.dictationEngine) {
                    ForEach(DictationEngine.allCases) { engine in
                        Text(engine.title).tag(engine)
                    }
                }
                Picker("While Hermes is working, Send…", selection: $preferences.busySend) {
                    ForEach(BusySendBehavior.allCases) { behavior in
                        Text(behavior.title).tag(behavior)
                    }
                }
                .accessibilityIdentifier("settings.busySend")
                Picker("Return key (hardware keyboard)", selection: $preferences.returnKey) {
                    ForEach(ReturnKeyMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .accessibilityIdentifier("settings.returnKey")
                Toggle("HTML previews: Allow network by default", isOn: $htmlPreviewNetworkByDefault)
                    .accessibilityIdentifier("settings.htmlPreviewNetwork")
            } header: {
                Text("Chat")
            } footer: {
                Text(
                    "While a reply is running, a button next to Send always adds your message to the queue. "
                        + "Queued messages go out when the reply ends. \(preferences.returnKey.detail) "
                        + "HTML and SVG previews run without network access unless you allow it, per preview or here; "
                        + "with it a page can load images, scripts, videos and embeds from the internet."
                )
            }

            if filesStore != nil {
                Section {
                    Button { openFiles(FilesLaunch(start: .profileDefault)) } label: {
                        HStack {
                            Label("Files", systemImage: "folder")
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings.files")
                } header: {
                    Text("Files")
                } footer: {
                    Text("""
                        Browse, preview and upload files in the folders your Hermes server shares. \
                        Opens in Hermes' default working folder.
                        """)
                }
            }

            LiveActivitySettingsSection(preferences: preferences)

            LinkOpeningSettingsSection()

            Section {
                editModelsRow
            } header: {
                Text("Models")
            } footer: {
                Text("Choose which models the pickers list. This stays on this iPhone.")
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
        .task {
            await model.revalidate()
            await bots.revalidate()
            await model.catalog.load(profile: nil)
        }
        .refreshable {
            await model.load()
            await bots.refresh()
        }
        .animation(.easeOut(duration: 0.2), value: model.hasLoaded)
        .confirmationDialog("Sign out of Hermes?", isPresented: $model.isConfirmingSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { Task { await model.confirmSignOut() } }
                .accessibilityIdentifier("settings.signOut.confirm")
        } message: {
            Text("You'll need to sign in again to use \(model.serverURL).")
        }
    }

    // MARK: Agents

    /// "Hermes (Default)" first, then the specialised agents. Rows of the same height stand in until the list is known.
    private var agentsSection: some View {
        Section {
            if bots.bots.isEmpty {
                ForEach(0..<2, id: \.self) { _ in agentPlaceholder }
            } else {
                ForEach(Self.ordered(bots.bots)) { bot in
                    NavigationLink(value: AgentRoute(name: bot.name)) {
                        AgentSettingsRow(bot: bot, avatar: bots.avatar(for: bot), size: avatarSize)
                    }
                    .accessibilityIdentifier("agent.row.\(bot.name)")
                }
            }
            Button { newAgent() } label: {
                Label("New Agent", systemImage: "plus.circle.fill")
            }
            .accessibilityIdentifier("agents.new")
        } header: {
            Text("Agents")
        } footer: {
            Text("Hermes handles everyday chats. Agents are specialists with their own model, skills and instructions.")
        }
    }

    private var agentPlaceholder: some View {
        HStack(spacing: Theme.Spacing.m) {
            Circle().fill(.quaternary).frame(width: avatarSize, height: avatarSize)
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text("Agent name").font(.headline)
                Text("@handle").font(.subheadline)
            }
            .redacted(reason: .placeholder)
        }
        .frame(minHeight: avatarSize)
        .padding(.vertical, Theme.Spacing.xs)
        .accessibilityHidden(true)
    }

    /// The default agent first, then the others by name.
    nonisolated static func ordered(_ bots: [BotProfile]) -> [BotProfile] {
        bots.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    // MARK: Models

    @ViewBuilder private var editModelsRow: some View {
        if let options = model.catalog.options(for: nil) {
            NavigationLink {
                ManageModelsView(options: options, filter: model.filter)
            } label: {
                Label("Edit Models", systemImage: "slider.horizontal.3")
            }
            .accessibilityIdentifier("settings.editModels")
        } else {
            Label("Edit Models", systemImage: "slider.horizontal.3")
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("settings.editModels")
        }
    }

    // MARK: Rows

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
        // The separator starts at the name column, whatever the avatar holds (see `BotRow`).
        .alignmentGuide(.listRowSeparatorLeading) { [inset = avatarSize + Theme.Spacing.m] _ in inset }
        .accessibilityElement(children: .combine)
    }

    private var connectionText: String {
        switch status.state {
        case .connected: "Connected"
        case .connecting: "Connecting…"
        case .reconnecting: "Reconnecting…"
        case .disconnected: "Offline"
        case .failed: "Sign-in required"
        }
    }

    private var connectionColor: Color {
        switch status.state {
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

/// One agent in Settings: avatar, name (the default one is "Hermes (Default)"), handle and model.
private struct AgentSettingsRow: View {
    let bot: BotProfile
    let avatar: UIImage?
    let size: CGFloat

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            AvatarView(name: bot.title, image: avatar, look: AvatarLook(bot), size: size)
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(bot.isDefault ? "\(bot.title) (Default)" : bot.title).font(.headline).fadeTruncation().lineLimit(1)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary).fadeTruncation().lineLimit(1)
            }
        }
        .frame(minHeight: size)
        .padding(.vertical, Theme.Spacing.xs)
        // The separator starts at the name column, whatever the avatar holds (see `BotRow`).
        .alignmentGuide(.listRowSeparatorLeading) { [inset = size + Theme.Spacing.m] _ in inset }
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        var parts = ["@\(bot.name)"]
        if let model = bot.model, !model.isEmpty { parts.append(ModelDisplayName.displayName(model)) }
        if bot.meta?.hidden == true { parts.append("Hidden") }
        return parts.joined(separator: " · ")
    }
}
