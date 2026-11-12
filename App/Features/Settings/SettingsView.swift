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
    @Environment(\.proxySession) private var proxySession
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
                if proxySession.lapsed {
                    Button("Sign In to Proxy…", action: proxySession.signIn)
                        .disabled(proxySession.isSigningIn)
                        .accessibilityIdentifier("settings.proxy.signIn")
                }
            }

            agentsSection

            Section {
                Toggle("Show Reasoning", isOn: $preferences.showReasoning)
                    .accessibilityIdentifier("settings.showReasoning")
                Toggle("Show Tool Calls", isOn: $preferences.showToolActivity)
                    .accessibilityIdentifier("settings.showToolCalls")
                NavigationLink {
                    WorkingIndicatorSettingsView(preferences: preferences)
                } label: {
                    LabeledContent("Working Indicator", value: preferences.workingIndicator.title)
                }
                .accessibilityIdentifier("settings.workingIndicator")
                Picker("Send While Working", selection: $preferences.busySend) {
                    ForEach(BusySendBehavior.allCases) { behavior in
                        Text(behavior.title).tag(behavior)
                    }
                }
                .accessibilityIdentifier("settings.busySend")
                Picker("Dictation", selection: $preferences.dictationEngine) {
                    ForEach(DictationEngine.allCases) { engine in
                        Text(engine.title).tag(engine)
                    }
                }
            } header: {
                Text("Chat")
            } footer: {
                Text(Self.chatFooter)
            }

            Section {
                Picker("Return Key", selection: $preferences.returnKey) {
                    ForEach(ReturnKeyMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .accessibilityIdentifier("settings.returnKey")
            } header: {
                Text("Hardware Keyboard")
            } footer: {
                Text(preferences.returnKey.detail)
            }

            Section {
                Toggle("Allow Network by Default", isOn: $htmlPreviewNetworkByDefault)
                    .accessibilityIdentifier("settings.htmlPreviewNetwork")
            } header: {
                Text("HTML Previews")
            } footer: {
                Text("Off by default. Pages can load content from the internet when on.")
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
                } footer: {
                    Text("Browse and upload files in your server's shared folders.")
                }
            }

            LiveActivitySettingsSection(preferences: preferences)

            LinkOpeningSettingsSection()

            Section {
                editModelsRow
            } footer: {
                Text("Choose which models appear in pickers on this iPhone.")
            }

            if model.hasStorage { storageSection }

            Section("About") {
                LabeledContent("Version", value: Self.appVersion)
            }

            Section {
                Button("Sign out", role: .destructive) { model.requestSignOut() }
                    .frame(maxWidth: .infinity)
                    .disabled(model.isSigningOut)
                    .accessibilityIdentifier("settings.signOut")
                    // On iOS 26 a confirmation dialog is a bubble anchored to the view it is attached to: on the Form it
                    // pointed at the middle of the screen instead of at the button.
                    .confirmationDialog("Sign out of Hermes?", isPresented: $model.isConfirmingSignOut, titleVisibility: .visible) {
                        Button("Sign out", role: .destructive) { Task { await model.confirmSignOut() } }
                            .accessibilityIdentifier("settings.signOut.confirm")
                    } message: {
                        Text("You'll need to sign in again to use \(model.serverURL).")
                    }
            }
        }
        .connectionStatusTitle("Settings")
        // The session already loaded these when it started; this only refreshes values older than half a minute.
        .task {
            await model.revalidate()
            await bots.revalidate()
            await model.catalog.load(profile: nil)
        }
        .task { await model.refreshStorage() }
        .refreshable {
            await model.load()
            await bots.refresh()
        }
        .animation(.easeOut(duration: 0.2), value: model.hasLoaded)
    }

    // MARK: Agents

    /// "Hermes (Default)" first, then the specialised agents. Rows of the same height stand in until the list is known.
    private var agentsSection: some View {
        Section {
            if bots.bots.isEmpty {
                agentPlaceholders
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
            Text("Agents are specialists with their own model, skills and instructions.")
        }
    }

    /// The agents' rows of a list that has not answered yet: the real row, redacted, with the agents the last launch saw
    /// (`BotsViewModel.lastLaunchBots`; two samples on a first launch), so what follows does not move when the list arrives.
    private var agentPlaceholders: some View {
        let known = Self.ordered(bots.lastLaunchBots)
        let agents = known.isEmpty
            ? [BotProfile(name: "default", model: "claude-sonnet", isDefault: true), BotProfile(name: "agent", displayName: "Agent name")]
            : known
        return ForEach(agents) { bot in
            AgentSettingsRow(bot: bot, avatar: nil, size: avatarSize, placeholder: true)
                .redacted(reason: .placeholder)
                .accessibilityHidden(true)
        }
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

    // MARK: Storage

    /// The chats this iPhone keeps to show at once: how much they take, and clearing them. The row is there from the first
    /// frame; the figure is a placeholder of the same size until it is read.
    private var storageSection: some View {
        Section {
            LabeledContent("Saved Chats") {
                if let bytes = model.storedBytes {
                    Text(Self.sizeText(bytes))
                } else {
                    Text("0.0 MB").redacted(reason: .placeholder)
                }
            }
            .accessibilityIdentifier("settings.storage")
            Button("Clear Saved Chats", role: .destructive) { Task { await model.clearStorage() } }
                .disabled(model.storedBytes == 0)
                .accessibilityIdentifier("settings.storage.clear")
        } header: {
            Text("Storage")
        } footer: {
            Text("Recent chats are kept on this iPhone so they open at once, offline too.")
        }
    }

    nonisolated static func sizeText(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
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
                } else {
                    Text("Signed-in account").font(.headline).redacted(reason: .placeholder)
                }
                // The detail arrives with the identity, after the name (kept with the account) is drawn: its line is held
                // until the server has answered, and dropped (the card keeps its height) when there is none.
                if let detail = model.accountDetail, detail != model.accountName {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                } else if !model.hasLoaded {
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

    /// What the two switches hide, exactly (the rows, the live lines, and what stays whatever is chosen).
    private static let chatFooter = """
        Show Reasoning: the model's thinking text. Show Tool Calls: the rows for commands, file edits and searches, \
        while a reply streams and in history alike, and the names of tools in the status lines (in the chat, in the Chats \
        list and on the Lock Screen). Failed calls and approval and question cards always show.
        """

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

    var placeholder = false

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            if placeholder {
                AvatarView(badge: .placeholderAvatar, size: size)
            } else {
                AvatarView(name: bot.title, image: avatar, look: AvatarLook(bot), size: size)
            }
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
        var parts = ["@\(BotMentions.handle(of: bot))"]
        if let model = bot.model, !model.isEmpty { parts.append(ModelDisplayName.displayName(model)) }
        if bot.meta?.hidden == true { parts.append("Hidden") }
        return parts.joined(separator: " · ")
    }
}
