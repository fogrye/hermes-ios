import HermesCore
import SwiftUI

/// Root of the Bots tab: Hermes profiles in the user's sections (pinned first); tapping one opens its "Bot Chat".
struct BotsView: View {
    @Bindable var model: BotsViewModel
    /// Opens the agent's settings page.
    var openAgent: (String) -> Void = { _ in }
    var setPinned: (BotProfile, Bool) -> Void = { _, _ in }
    var setHidden: (BotProfile, Bool) -> Void = { _, _ in }
    /// The gateway's group chats (rooms), when it can host them, and the sheet that creates one.
    var rooms: RoomsViewModel?
    var roomResolver = RoomMemberResolver(bots: nil)
    var newRoom: () -> Void = {}
    @Environment(\.newAgent) private var newAgent
    @Environment(\.awaitingInput) private var awaitingInput
    @Environment(\.scenePhase) private var scenePhase
    @State private var isOnScreen = false
    /// Row ages ("1h") refresh every minute.
    @State private var now = Date()
    @State private var sectionDialog: SectionDialog?
    @State private var sectionName = ""
    /// The line counts of the rows on screen: a row keeps its height while it is visible.
    @State private var botShapes = RowShapes<String, BotRowShape>()
    @State private var roomShapes = RowShapes<String, RoomRowShape>()
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The faces of a group chat row (`RoomRowView`) at the current text size.
    @ScaledMetric(relativeTo: .body) private var roomFaceSize: CGFloat = 26

    /// Where a group chat row's text starts, for its divider: after the narrowest faces column.
    private var roomTextInset: CGFloat { dynamicTypeSize.isAccessibilitySize ? 0 : roomFaceSize * 2 + Theme.Spacing.m }

    /// The one name dialog: a new section (filing an agent into it when it came from that agent's menu) or a rename.
    private enum SectionDialog: Identifiable {
        case create(filing: String?)
        case rename(id: String, name: String)

        var id: String {
            switch self {
            case let .create(filing): "create:\(filing ?? "")"
            case let .rename(id, _): "rename:\(id)"
            }
        }
    }

    var body: some View {
        content
            .animation(.easeOut(duration: 0.2), value: stateKey)
            .navigationTitle("Bots")
            .navigationBarTitleDisplayMode(.large)
            // The session loaded the bots when it started; this retries a failed load and refreshes stale data silently.
            .task { await model.revalidate() }
            // The group-chat list is polled only while this list is on screen (an open room polls its own log).
            .onAppear { isOnScreen = true; if scenePhase == .active { rooms?.start() } }
            .onDisappear { isOnScreen = false; rooms?.stop() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, isOnScreen { rooms?.start() } else { rooms?.stop() }
            }
            .minuteClock($now)
            .toast($model.toast)
            .safeAreaInset(edge: .bottom) { undoBanner }
            .animation(.snappy, value: model.deletedSection)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { newAgent() } label: { Label("New Agent", systemImage: "person.badge.plus") }
                            .accessibilityIdentifier("bots.new.agent")
                        Button { present(.create(filing: nil)) } label: { Label("New Section", systemImage: "folder.badge.plus") }
                            .accessibilityIdentifier("bots.new.section")
                        if rooms?.capabilitiesAvailable == true {
                            Button { newRoom() } label: { Label("New Group Chat", systemImage: "person.3") }
                                .accessibilityIdentifier("bots.new.room")
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("New")
                    .accessibilityIdentifier("bots.new")
                }
            }
            .alert(dialogTitle, isPresented: isShowingDialog) {
                TextField("Name", text: $sectionName)
                    .accessibilityIdentifier("bots.section.name")
                Button("Cancel", role: .cancel) {}
                Button(dialogConfirm) { commitDialog() }
                    .disabled(sectionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("bots.section.confirm")
            }
    }

    /// Which screen the tab shows; a change crossfades (skeleton → rows), the first appearance never animates. Rows whose
    /// pictures are still on their way (a cold start with nothing cached) stay behind the skeleton, so no row ever draws
    /// an avatar that then changes.
    private var stateKey: Int {
        let bots = model.visibleBots
        if model.bots.isEmpty, model.loadState == .idle || model.loadState == .loading { return 0 }
        if case .failed = model.loadState, model.bots.isEmpty { return 1 }
        if !model.bots.isEmpty, !model.firstPaintReleased, !model.avatarsReady(forProfiles: model.bots.map { Optional($0.name) }) {
            return 0
        }
        if bots.isEmpty, model.hiddenBots.isEmpty { return 2 }
        return 3
    }

    @ViewBuilder private var content: some View {
        switch stateKey {
        case 0:
            List {
                ForEach(0..<6, id: \.self) { index in
                    SkeletonRow(titleWidth: [0.45, 0.6, 0.35][index % 3])
                        .padding(.vertical, Theme.Spacing.xs)
                        .rowDivider(isLast: index == 5)
                }
            }
            .listStyle(.plain)
            .scrollDisabled(true)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel("Loading bots")
            .transition(.opacity)
        case 1:
            ContentUnavailableView {
                Label("Couldn't load bots", systemImage: "wifi.exclamationmark")
            } description: {
                Text("Check your connection and try again.")
            } actions: {
                Button("Try again") { Task { await model.refresh() } }
                    .buttonStyle(.glass)
            }
            .transition(.opacity)
        case 2:
            ContentUnavailableView("No bots yet.", systemImage: "person.2")
                .transition(.opacity)
        default:
            list
                .transition(.opacity)
        }
    }

    // MARK: List

    private var list: some View {
        let blocks = model.blocks
        let sectioned = !model.sections.sections.isEmpty
        return List {
            roomsSection
            ForEach(blocks) { block in
                if sectioned {
                    if block.section != nil || !block.bots.isEmpty {
                        Section {
                            if !model.sections.isCollapsed(block.id) {
                                rows(of: block)
                            }
                        } header: {
                            header(of: block)
                        }
                    }
                } else {
                    Section { rows(of: block) }
                }
            }
            hiddenSection
        }
        .listStyle(.plain)
        .refreshable { await model.pullToRefresh() }
        .animation(.snappy, value: blocks.flatMap { [$0.id] + $0.bots.map(\.name) })
        .animation(.snappy, value: model.sections.collapsed)
        .accessibilityIdentifier("bots.list")
    }

    /// Group chats above the agents, as Desktop lists rooms beside Bot DMs.
    @ViewBuilder private var roomsSection: some View {
        if let rooms, rooms.capabilitiesAvailable, !rooms.rooms.isEmpty {
            Section {
                ForEach(rooms.rooms) { row in
                    NavigationLink(value: RoomRoute(room: row.room)) {
                        RoomRowView(row: row, resolver: roomResolver, now: now, shapes: roomShapes)
                    }
                    .navigationLinkIndicatorVisibility(.hidden)
                    .accessibilityIdentifier("room.row.\(row.room.id)")
                    .rowDivider(isLast: row.id == rooms.rooms.last?.id, leadingInset: roomTextInset)
                }
            } header: {
                Text("Group Chats").contentListHeader()
            }
        }
    }

    @ViewBuilder private func rows(of block: BotSectionBlock) -> some View {
        if block.bots.isEmpty, block.section != nil {
            Text("No agents here. Use “Move to Section” on an agent.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("bots.section.empty")
                .listRowSeparator(.hidden)
        }
        ForEach(block.bots) { bot in
            row(bot).rowDivider(isLast: bot.id == block.bots.last?.id)
        }
    }

    private func row(_ bot: BotProfile, dimmed: Bool = false) -> some View {
        NavigationLink(value: ChatTarget.bot(bot)) {
            BotRow(
                bot: bot, avatar: model.avatar(for: bot), now: now,
                awaitingInput: bot.canonicalSession.map { awaitingInput?.isAwaiting($0.id) ?? false } ?? false,
                isWorking: isWorking(bot), shapes: botShapes
            )
            .opacity(dimmed ? 0.55 : 1)
        }
        .navigationLinkIndicatorVisibility(.hidden)
        .accessibilityIdentifier("bot.row.\(bot.name)")
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            let pinned = bot.meta?.pinned ?? false
            Button { setPinned(bot, !pinned) } label: {
                pinned ? Label("Unpin", systemImage: "pin.slash") : Label("Pin", systemImage: "pin")
            }
            .tint(.orange)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            let hidden = bot.meta?.hidden ?? false
            Button { setHidden(bot, !hidden) } label: {
                hidden ? Label("Show", systemImage: "eye") : Label("Hide", systemImage: "eye.slash")
            }
            .tint(.gray)
        }
        .contextMenu { menu(for: bot) }
    }

    /// The Bot Chat runs a turn now: the gateway's live status once known, the profile's `worker_session` before.
    private func isWorking(_ bot: BotProfile) -> Bool {
        guard let awaitingInput, let session = bot.canonicalSession else { return bot.isWorking }
        return awaitingInput.isWorking(session.id, serverActive: bot.isWorking)
    }

    @ViewBuilder private func menu(for bot: BotProfile) -> some View {
        Button { openAgent(bot.name) } label: { Label("Agent Settings", systemImage: "slider.horizontal.3") }
        let pinned = bot.meta?.pinned ?? false
        Button { setPinned(bot, !pinned) } label: {
            pinned ? Label("Unpin", systemImage: "pin.slash") : Label("Pin", systemImage: "pin")
        }
        Menu {
            ForEach(model.sections.sections) { section in
                Button {
                    Task { await model.file([bot.name], under: section) }
                } label: {
                    if bot.meta?.sectionID == section.id {
                        Label(section.name, systemImage: "checkmark")
                    } else {
                        Text(section.name)
                    }
                }
            }
            if bot.meta?.sectionID != nil {
                Button { Task { await model.file([bot.name], under: nil) } } label: {
                    Label("Remove from Section", systemImage: "tray")
                }
            }
            Button { present(.create(filing: bot.name)) } label: { Label("New Section…", systemImage: "folder.badge.plus") }
        } label: {
            Label("Move to Section", systemImage: "folder")
        }
        let hidden = bot.meta?.hidden ?? false
        Button { setHidden(bot, !hidden) } label: {
            hidden ? Label("Show in Bots", systemImage: "eye") : Label("Hide from Bots", systemImage: "eye.slash")
        }
    }

    // MARK: Section headers

    private func header(of block: BotSectionBlock) -> some View {
        let collapsed = model.sections.isCollapsed(block.id)
        return HStack(spacing: 0) {
            Button {
                model.sections.toggleCollapsed(block.id)
            } label: {
                HStack(spacing: Theme.Spacing.xs) {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.bold))
                        .rotationEffect(.degrees(collapsed ? 0 : 90))
                    Text(block.section?.name ?? "Unassigned")
                    Text("\(block.bots.count)")
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(block.section?.name ?? "Unassigned"), \(block.bots.count) agents")
            .accessibilityHint(collapsed ? "Collapsed. Double tap to expand." : "Expanded. Double tap to collapse.")
            .accessibilityIdentifier("bots.section.\(block.section?.name ?? "unassigned")")
            .contextMenu {
                if let section = block.section { sectionMenu(section) }
            }
            // A long press on a list header does not reach the context menu, so the section's actions are also here.
            if let section = block.section {
                Menu { sectionMenu(section) } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 44, height: 32)
                        .contentShape(.rect)
                }
                .accessibilityLabel("Options for \(section.name)")
                .accessibilityIdentifier("bots.section.options.\(section.name)")
            }
        }
        .contentListHeader()
    }

    @ViewBuilder private func sectionMenu(_ section: BotSection) -> some View {
        Button { present(.rename(id: section.id, name: section.name)) } label: { Label("Rename", systemImage: "pencil") }
        Button { model.moveSection(section.id, by: -1) } label: { Label("Move Up", systemImage: "arrow.up") }
            .disabled(model.sections.sections.first?.id == section.id)
        Button { model.moveSection(section.id, by: 1) } label: { Label("Move Down", systemImage: "arrow.down") }
            .disabled(model.sections.sections.last?.id == section.id)
        Button(role: .destructive) { Task { await model.deleteSection(section.id) } } label: {
            Label("Delete Section", systemImage: "trash")
        }
    }

    // MARK: Hidden

    @ViewBuilder private var hiddenSection: some View {
        let hidden = model.hiddenBots
        if !hidden.isEmpty {
            Section {
                if model.showsHidden {
                    ForEach(hidden) { bot in
                        row(bot, dimmed: true)
                            .rowDivider(isLast: bot.id == hidden.last?.id)
                    }
                }
            } header: {
                Button {
                    model.showsHidden.toggle()
                } label: {
                    HStack(spacing: Theme.Spacing.xs) {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                            .rotationEffect(.degrees(model.showsHidden ? 90 : 0))
                        Text("Hidden")
                        Text("\(hidden.count)").foregroundStyle(.tertiary).monospacedDigit()
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                    .contentListHeader()
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("bots.hidden")
            }
        }
    }

    // MARK: Undo

    @ViewBuilder private var undoBanner: some View {
        if let deleted = model.deletedSection {
            HStack(spacing: Theme.Spacing.m) {
                Text("Deleted “\(deleted.section.name)”")
                    .font(.subheadline)
                    .fadeTruncation()
                    .lineLimit(1)
                Button("Undo") { Task { await model.undoDeleteSection() } }
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("bots.section.undo")
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, Theme.Spacing.m)
            .glassEffect(.regular, in: .capsule)
            .padding(.bottom, Theme.Spacing.s)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    // MARK: Name dialog

    private func present(_ dialog: SectionDialog) {
        switch dialog {
        case .create: sectionName = ""
        case let .rename(_, name): sectionName = name
        }
        sectionDialog = dialog
    }

    private var isShowingDialog: Binding<Bool> {
        Binding(get: { sectionDialog != nil }, set: { if !$0 { sectionDialog = nil } })
    }

    private var dialogTitle: String {
        if case .rename = sectionDialog { "Rename Section" } else { "New Section" }
    }

    private var dialogConfirm: String {
        if case .rename = sectionDialog { "Rename" } else { "Create" }
    }

    private func commitDialog() {
        let name = sectionName
        switch sectionDialog {
        case let .create(filing): Task { await model.createSection(named: name, filing: filing.map { [$0] } ?? []) }
        case let .rename(id, _): Task { await model.renameSection(id, to: name) }
        case nil: break
        }
        sectionDialog = nil
    }
}
