import HermesCore
import HermesMarkdown
import SwiftUI

/// Settings tab: the account, the agents (each configured on its own page), models, files, chat preferences, storage and
/// sign out, laid out as the Settings board draws it: hairline-bordered cards of 50pt rows.
///
/// Every row exists from the first frame: values that are still on their way show as redacted placeholders of the same
/// size and are replaced in place, so nothing is inserted above or below what the reader sees.
struct SettingsView: View {
    @Bindable var model: SettingsViewModel
    var bots: BotsViewModel
    var status: ConnectionStatus

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .headline) private var avatarSize = 52
    @Environment(\.openFiles) private var openFiles
    @Environment(\.filesStore) private var filesStore
    @Environment(\.proxySession) private var proxySession
    @AppStorage(HTMLNetworkChoices.defaultKey) private var htmlPreviewNetworkByDefault = false
    @AppStorage(LinkOpening.storageKey) private var linksOpenInApp = true
    @State private var isConfirmingClear = false

    var body: some View {
        @Bindable var preferences = model.preferences
        ScrollView {
            VStack(spacing: 20) {
                if verticalSizeClass == .compact {
                    // Landscape: the account and Agents / Models / Files on the left, Chat on the right, 46pt rows.
                    HStack(alignment: .top, spacing: 16) {
                        VStack(spacing: 14) { leftColumn }.frame(maxWidth: .infinity)
                        VStack(spacing: 14) {
                            chatGroup
                            VoiceSettingsSection(preferences: preferences)
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    leftColumn
                    chatGroup
                    VoiceSettingsSection(preferences: preferences)
                }

                NotificationSettingsGroup(preferences: preferences)

                GraphiteGroup(title: "Hardware Keyboard", footer: preferences.returnKey.detail) {
                    menuRow("Return Key", value: preferences.returnKey.title, id: "settings.returnKey") {
                        Picker("Return Key", selection: $preferences.returnKey) {
                            ForEach(ReturnKeyMode.allCases) { Text($0.title).tag($0) }
                        }
                    }
                }

                GraphiteGroup(
                    title: "HTML Previews", footer: "Off by default. Pages can load content from the internet when on."
                ) {
                    Toggle("Allow Network by Default", isOn: $htmlPreviewNetworkByDefault)
                        .toggleStyle(GraphiteToggleStyle())
                        .accessibilityIdentifier("settings.htmlPreviewNetwork")
                }

                GraphiteGroup(title: "Links", footer: "Long-press a link for Open in Safari.") {
                    menuRow("Open links in", value: linksOpenInApp ? "Hermes" : "Safari", id: "settings.linksOpenIn") {
                        Picker("Open links in", selection: $linksOpenInApp) {
                            Text("Hermes").tag(true)
                            Text("Safari").tag(false)
                        }
                    }
                }

                DiagnosticsSettingsGroup(model: model)

                GraphiteGroup(title: "About") {
                    GraphiteRow(title: "Version") { GraphiteValue(text: Self.appVersion, mono: true) }
                }

                GraphiteCard {
                    if model.hasStorage { storageRow }
                    Button { model.requestSignOut() } label: {
                        GraphiteRow(title: "Sign Out", titleColor: Theme.dangerInk) {}
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isSigningOut)
                    .accessibilityIdentifier("settings.signOut")
                    // On iOS 26 a confirmation dialog is a bubble anchored to the view it is attached to: on the scroll
                    // view it pointed at the middle of the screen instead of at the button.
                    .confirmationDialog("Sign out of Hermes?", isPresented: $model.isConfirmingSignOut, titleVisibility: .visible) {
                        Button("Sign out", role: .destructive) { Task { await model.confirmSignOut() } }
                            .accessibilityIdentifier("settings.signOut.confirm")
                    } message: {
                        Text("You'll need to sign in again to use \(model.serverURL).")
                    }
                }
            }
            .environment(\.graphiteRowHeight, verticalSizeClass == .compact ? 46 : 50)
            .frame(maxWidth: Theme.Layout.columnWidth)
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.top, verticalSizeClass == .compact ? Theme.Spacing.xs : Theme.Spacing.l)
            .padding(.bottom, Theme.Spacing.xl)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.ground)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(verticalSizeClass == .compact ? .inline : .automatic)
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

    @ViewBuilder private var leftColumn: some View {
        accountCard
        if proxySession.lapsed || isRefused {
            GraphiteCard {
                if proxySession.lapsed || proxySession.isBehindProxy {
                    Button(action: proxySession.signIn) {
                        GraphiteRow(title: "Sign In to Proxy…") {}
                    }
                    .buttonStyle(.plain)
                    .disabled(proxySession.isSigningIn)
                    .accessibilityIdentifier("settings.proxy.signIn")
                } else {
                    Button(action: proxySession.reconnect) {
                        GraphiteRow(title: "Reconnect") {}
                    }
                    .buttonStyle(.plain)
                    .disabled(proxySession.isReconnecting)
                    .accessibilityIdentifier("settings.reconnect")
                }
            }
        }
        agentsCard
    }

    /// The socket was refused for good (it opens again by itself unless the account or the proxy turned this device down).
    private var isRefused: Bool {
        if case .failed = status.state { true } else { false }
    }

    private var chatGroup: some View {
        @Bindable var preferences = model.preferences
        return GraphiteGroup(title: "Chat") {
            Toggle("Show Reasoning", isOn: $preferences.showReasoning)
                .accessibilityIdentifier("settings.showReasoning")
            Toggle("Show Tool Calls", isOn: $preferences.showToolActivity)
                .accessibilityIdentifier("settings.showToolCalls")
            LiveActivitySettingsSection(preferences: preferences)
            menuRow("Send While Working", value: preferences.busySend.title, id: "settings.busySend") {
                Picker("Send While Working", selection: $preferences.busySend) {
                    ForEach(BusySendBehavior.allCases) { Text($0.title).tag($0) }
                }
            }
            NavigationLink {
                WorkingIndicatorSettingsView(preferences: preferences)
            } label: {
                GraphiteRow(title: "Working Indicator") {
                    GraphiteValue(text: preferences.workingIndicator.title)
                    GraphiteChevron()
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.workingIndicator")
            menuRow("Dictation", value: preferences.dictationEngine.title, id: "settings.dictation") {
                Picker("Dictation", selection: $preferences.dictationEngine) {
                    ForEach(DictationEngine.allCases) { Text($0.title).tag($0) }
                }
            }
        }
        .toggleStyle(GraphiteToggleStyle())
    }

    // MARK: Account

    /// Avatar, name, "host · user" and the connection with the server's version, as one card.
    private var accountCard: some View {
        HStack(spacing: 14) {
            if model.isIdentityKnown {
                AvatarView(name: model.accountName, image: nil, color: nil, size: avatarSize)
            } else {
                Circle().fill(.quaternary).frame(width: avatarSize, height: avatarSize)
            }
            VStack(alignment: .leading, spacing: 3) {
                if model.isIdentityKnown {
                    Text(model.accountName).font(.headline).lineLimit(1)
                } else {
                    Text("Signed-in account").font(.headline).redacted(reason: .placeholder)
                }
                Text(accountLine)
                    .font(Font.meta(.caption)).foregroundStyle(Theme.ink2)
                    .lineLimit(1).fadeTruncation()
                    .textSelection(.enabled)
                HStack(spacing: 6) {
                    Circle().fill(connectionColor).frame(width: 6, height: 6)
                    Text(connectionLine).font(Font.meta(.caption2)).foregroundStyle(Theme.ink3).lineLimit(1)
                }
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.hairline, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    private var accountLine: String {
        let host = model.account.server.baseURL.host() ?? model.serverURL
        guard let detail = model.accountDetail, detail != host else { return host }
        return "\(host) · \(detail)"
    }

    private var connectionLine: String {
        let state = connectionText.lowercased()
        guard let version = model.hermesVersion else { return state }
        return "\(state) · hermes \(version)"
    }

    // MARK: Agents, models, files

    private var agentsCard: some View {
        GraphiteCard {
            NavigationLink(value: AgentsListRoute()) {
                GraphiteRow(title: "Agents") {
                    agentStack
                    Text("\(max(bots.bots.count, bots.lastLaunchBots.count))")
                        .font(Font.meta(.caption)).foregroundStyle(Theme.ink2)
                    GraphiteChevron()
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.agents")
            modelsRow
            if filesStore != nil {
                Button { openFiles(FilesLaunch(start: .profileDefault)) } label: {
                    GraphiteRow(title: "Files") { GraphiteChevron() }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.files")
            }
        }
    }

    /// The first three agents' avatars, overlapping, ringed in the card's colour.
    private var agentStack: some View {
        let list = Self.ordered(bots.bots.isEmpty ? bots.lastLaunchBots : bots.bots).prefix(3)
        return HStack(spacing: -10) {
            ForEach(Array(list)) { bot in
                AvatarView(name: bot.title, image: bots.avatar(for: bot), look: AvatarLook(bot), size: 24)
                    .padding(2)
                    .background(Theme.surface, in: Circle())
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private var modelsRow: some View {
        if let options = model.catalog.options(for: nil) {
            let shown = ModelPickerContent.manageSections(options: options, preferences: model.filter.preferences, query: "")
                .reduce(0) { $0 + $1.shownCount }
            NavigationLink {
                ManageModelsView(options: options, filter: model.filter)
            } label: {
                GraphiteRow(title: "Models") {
                    GraphiteValue(text: "\(shown) shown", mono: true)
                    GraphiteChevron()
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.editModels")
        } else {
            GraphiteRow(title: "Models") {
                GraphiteValue(text: "0 shown", mono: true).redacted(reason: .placeholder)
                GraphiteChevron()
            }
            .accessibilityIdentifier("settings.editModels")
        }
    }

    /// The default agent first, then the others by name.
    nonisolated static func ordered(_ bots: [BotProfile]) -> [BotProfile] {
        bots.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    // MARK: Storage

    /// The chats this iPhone keeps to show at once: how much they take. A tap offers to clear them. The row is there from
    /// the first frame; the figure is a placeholder of the same size until it is read.
    private var storageRow: some View {
        Button { isConfirmingClear = true } label: {
            GraphiteRow(title: "Saved Chats") {
                if let bytes = model.storedBytes {
                    GraphiteValue(text: Self.sizeText(bytes), mono: true)
                } else {
                    GraphiteValue(text: "0.0 MB", mono: true).redacted(reason: .placeholder)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(model.storedBytes == 0)
        .accessibilityIdentifier("settings.storage")
        .confirmationDialog("Clear saved chats?", isPresented: $isConfirmingClear, titleVisibility: .visible) {
            Button("Clear Saved Chats", role: .destructive) { Task { await model.clearStorage() } }
                .accessibilityIdentifier("settings.storage.clear")
        } message: {
            Text("Recent chats are kept on this iPhone so they open at once, offline too. They load again from the server.")
        }
    }

    nonisolated static func sizeText(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    // MARK: Rows

    /// A row whose value is chosen from a menu: title, the chosen value and a chevron.
    private func menuRow<Options: View>(_ title: String, value: String, id: String, @ViewBuilder options: () -> Options) -> some View {
        Menu {
            options()
        } label: {
            GraphiteRow(title: title) {
                GraphiteValue(text: value)
                GraphiteChevron()
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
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
        case .connected: Color(red: 0.247, green: 0.725, blue: 0.314)
        case .connecting, .reconnecting: .orange
        case .disconnected: Theme.ink3
        case .failed: Theme.dangerInk
        }
    }

    private static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }
}
