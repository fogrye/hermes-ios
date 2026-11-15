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
    @ScaledMetric(relativeTo: .body) private var botAvatarScale: CGFloat = 1

    /// Where a bot row's divider starts: after its 44 pt avatar and the gap.
    private var botTextInset: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 0 : RowAvatar.size(base: 44, scale: botAvatarScale) + Theme.Spacing.m
    }

    /// Where a group chat row's text starts, for its divider: after the faces slot.
    private var roomTextInset: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 0 : RoomRowView.slotWidth(faceSize: roomFaceSize) + Theme.Spacing.m
    }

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
            .background(Theme.ground)
            .animation(.easeOut(duration: 0.2), value: stateKey)
            .connectionStatusTitle("Bots")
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
            // An overlay, as for the other lists' undo toasts: the list underneath does not move while it comes and goes.
            .overlay(alignment: .bottom) { undoBanner }
            .animation(.snappy, value: model.deletedSection)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if rooms?.capabilitiesAvailable == true {
                        Button { newRoom() } label: { Image(systemName: "person.2.badge.plus") }
                            .accessibilityLabel("New Group Chat")
                            .accessibilityIdentifier("bots.new.room")
                    }
                    // Tap: a new agent. Long press: the rest (a section).
                    Menu {
                        Button { newAgent() } label: { Label("New Agent", systemImage: "person.badge.plus") }
                            .accessibilityIdentifier("bots.new.agent")
                        Button { present(.create(filing: nil)) } label: { Label("New Section", systemImage: "folder.badge.plus") }
                            .accessibilityIdentifier("bots.new.section")
                    } label: {
                        Image(systemName: "plus")
                    } primaryAction: {
                        newAgent()
                    }
                    .accessibilityLabel("New Agent")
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

    /// Which screen the tab shows; a change crossfades (loading → rows), the first appearance never animates. Rows whose
    /// pictures are still on their way (a cold start with nothing cached) stay in the loading state, so no row ever draws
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

    /// The loading state is the list itself with the last launch's agents, so the answer replaces them in place.
    @ViewBuilder private var content: some View {
        switch stateKey {
        case 1:
            ContentUnavailableView {
                Label("Couldn't load bots", systemImage: "wifi.exclamationmark")
            } description: {
                Text("Check your connection and try again.")
            } actions: {
                Button("Try again") { Task { await model.refresh() } }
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

    /// The agents in their sections; while loading, the last launch's agents (texts, order, sections) as `BotRow` lays them
    /// out, redacted and inert. Those rows keep no line counts: the live row works its own out when it replaces them in place.
    private var list: some View {
        let loading = stateKey == 0
        let source = loading ? model.placeholderBots(now: now) : model.bots
        let blocks = loading ? model.placeholderBlocks(source) : model.blocks
        let hidden = loading ? BotsViewModel.hidden(source) : model.hiddenBots
        let sectioned = !model.sections.sections.isEmpty
        // The pinned agents leave their sections for the grid at the top.
        let pinned = BotSections.sorted(blocks.flatMap(\.bots).filter { $0.meta?.pinned ?? false })
        let unpinned = blocks.map { BotSectionBlock(section: $0.section, bots: $0.bots.filter { !($0.meta?.pinned ?? false) }) }
        let first = loading ? (pinned.isEmpty ? unpinned.lazy.flatMap(\.bots).first?.id : nil) : nil
        // A section whose agents are all pinned is not empty: it shows no "No agents here" hint.
        let allPinned = Set(blocks.filter { !$0.bots.isEmpty && $0.bots.allSatisfy { $0.meta?.pinned ?? false } }.map(\.id))
        return List {
            pinnedSection(pinned, loading: loading)
            ForEach(unpinned) { block in
                if sectioned {
                    if block.section != nil || !block.bots.isEmpty {
                        Section {
                            if !model.sections.isCollapsed(block.id) {
                                rows(of: block, loading: loading, first: first, allPinned: allPinned.contains(block.id))
                            }
                        } header: {
                            header(of: block)
                        }
                    }
                } else {
                    Section {
                        rows(of: block, loading: loading, first: first, allPinned: allPinned.contains(block.id))
                    } header: {
                        Text("Agents").font(.footnote.weight(.semibold)).foregroundStyle(Theme.ink2).textCase(nil)
                    }
                }
            }
            roomsSection
            hiddenSection(hidden, loading: loading)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable { await model.pullToRefresh() }
        .animation(.snappy, value: blocks.flatMap { [$0.id] + $0.bots.map(\.name) })
        .animation(.snappy, value: model.sections.collapsed)
        .tracksListWidth()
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
                Text("Group Chats").font(.footnote.weight(.semibold)).foregroundStyle(Theme.ink2).textCase(nil)
            }
        }
    }

    /// The pinned agents as a grid of 64 pt avatars: as many 80 pt+ columns as fit (four on a phone held upright).
    @ViewBuilder private func pinnedSection(_ pinned: [BotProfile], loading: Bool) -> some View {
        if !pinned.isEmpty {
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 80), spacing: Theme.Spacing.s)], spacing: Theme.Spacing.m) {
                    ForEach(pinned) { bot in
                        if loading {
                            BotCell(bot: bot, placeholder: true)
                        } else {
                            NavigationLink(value: ChatTarget.bot(bot)) {
                                BotCell(
                                    bot: bot, avatar: model.avatar(for: bot),
                                    awaitingInput: bot.canonicalSession.map { awaitingInput?.isAwaiting($0.id) ?? false } ?? false,
                                    isWorking: isWorking(bot)
                                )
                            }
                            .buttonStyle(.plain)
                            .navigationLinkIndicatorVisibility(.hidden)
                            .accessibilityIdentifier("bot.row.\(bot.name)")
                            .contextMenu { menu(for: bot) }
                        }
                    }
                }
                .padding(.vertical, Theme.Spacing.s)
                .modifier(PinnedGridPlaceholder(loading: loading))
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: Theme.Spacing.m, bottom: 0, trailing: Theme.Spacing.m))
                .listRowSeparator(.hidden)
            } header: {
                Text("Pinned").font(.footnote.weight(.semibold)).foregroundStyle(Theme.ink2).textCase(nil)
            }
        }
    }

    @ViewBuilder private func rows(of block: BotSectionBlock, loading: Bool, first: String?, allPinned: Bool) -> some View {
        if block.bots.isEmpty, block.section != nil, !allPinned {
            Text("No agents here. Use “Move to Section” on an agent.")
                .font(.footnote)
                .foregroundStyle(Theme.ink2)
                .accessibilityIdentifier("bots.section.empty")
                .listRowSeparator(.hidden)
        }
        ForEach(block.bots) { bot in
            row(bot, loading: loading, first: first).rowDivider(isLast: bot.id == block.bots.last?.id, leadingInset: botTextInset)
        }
    }

    /// The live row, or while loading the same `BotRow` with the agent's last known texts, redacted and inert.
    @ViewBuilder private func row(_ bot: BotProfile, loading: Bool, first: String?, dimmed: Bool = false) -> some View {
        if loading {
            BotRow(bot: bot, avatar: nil, now: now, placeholder: true)
                .opacity(dimmed ? 0.55 : 1)
                .placeholderRow(label: bot.id == first ? "Loading bots" : nil, identifier: "bots.skeleton")
        } else {
            row(bot, dimmed: dimmed)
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
            .tint(Theme.ink)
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
                        .foregroundStyle(Theme.ink3)
                        .monospacedDigit()
                    Spacer(minLength: 0)
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.ink2)
                .textCase(nil)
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
                        .foregroundStyle(Theme.ink2)
                        .frame(width: 44, height: 32)
                        .contentShape(.rect)
                }
                .accessibilityLabel("Options for \(section.name)")
                .accessibilityIdentifier("bots.section.options.\(section.name)")
            }
        }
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

    @ViewBuilder private func hiddenSection(_ hidden: [BotProfile], loading: Bool) -> some View {
        if !hidden.isEmpty {
            Section {
                if model.showsHidden {
                    ForEach(hidden) { bot in
                        row(bot, loading: loading, first: nil, dimmed: true)
                            .rowDivider(isLast: bot.id == hidden.last?.id, leadingInset: botTextInset)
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
                        Text("\(hidden.count)").foregroundStyle(Theme.ink3).monospacedDigit()
                        Spacer(minLength: 0)
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.ink2)
                    .textCase(nil)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("bots.hidden")
            }
        }
    }

    // MARK: Undo

    @ViewBuilder private var undoBanner: some View {
        if let deleted = model.deletedSection {
            UndoToast(message: "Deleted “\(deleted.section.name)”") { Task { await model.undoDeleteSection() } }
                .padding(.horizontal, Theme.Spacing.l)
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

/// The loading grid is redacted and inert, as the rows are; the live grid is left alone.
private struct PinnedGridPlaceholder: ViewModifier {
    var loading: Bool

    func body(content: Content) -> some View {
        if loading {
            content.placeholderRow(label: "Loading bots", identifier: "bots.skeleton")
        } else {
            content
        }
    }
}
