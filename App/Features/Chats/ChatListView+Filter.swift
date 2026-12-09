import HermesCore
import SwiftUI

/// The chips of the Chats list and the one predicate behind them: a status chip (All, Waiting, Running) or a project chip, kept
/// per server (`ProjectsModel.filter`). The chip narrows the pinned rows and every other row first, whatever the grouping;
/// grouping, search, the empty states and the chips' counts all read the narrowed rows.
extension ChatListView {
    /// `session.active_list` has not answered yet (the socket is connecting or up): what runs or waits is not known (the
    /// server's `is_active` stays set for minutes after a turn ended), so the Running chip counts nothing and a Waiting /
    /// Running chip holds the loading state. A socket that is failing or retrying ends the wait: the rows use the server's flags.
    var liveStatusPending: Bool {
        guard awaitingInput?.hasLiveStatus == false else { return false }
        switch connectionStatus?.state {
        case .failed, .reconnecting: return false
        default: return true
        }
    }

    func isWaiting(_ session: SessionSummary) -> Bool { awaitingInput?.isAwaiting(session.id) ?? false }

    func isRunning(_ session: SessionSummary) -> Bool {
        awaitingInput?.isWorking(session.id, serverActive: session.isActive) ?? session.isActive
    }

    /// A chip is on (a status or a project).
    var isFiltering: Bool { filter != .all || projectFilter != nil }

    /// "Waiting", "Running" or the project's name: what narrows the list, for the search board and the empty states.
    var filterTitle: String? {
        if let id = projectFilter { return projects.node(id: id)?.label }
        return filter == .all ? nil : filter.title
    }

    func clearFilter() {
        projects.filter = ChatListFilter()
    }

    /// The one predicate every list reads: the status chip and the project chip, for the pinned rows and all the others.
    func matches(_ session: SessionSummary) -> Bool {
        filter.includes(session, isWaiting: isWaiting(session), isRunning: isRunning(session)) && inProject(session)
    }

    /// What a status chip hands the project layout (the project chip is applied by the rows filter and `scoped`).
    var narrowing: StatusNarrowing? {
        filter.noun.map { StatusNarrowing(noun: $0, keep: matches) }
    }

    func inProject(_ session: SessionSummary) -> Bool {
        projectFilter == nil || projects.index?.nodeID(for: session) == projectFilter
    }

    func filteredSessions(_ rows: [SessionSummary]) -> [SessionSummary] {
        projects.filter.apply(to: rows, waiting: isWaiting, running: isRunning, inProject: inProject)
    }

    func filteredSections(_ sections: [SessionSection]) -> [SessionSection] {
        let kept = filter.apply(to: sections, waiting: isWaiting, running: isRunning)
        guard projectFilter != nil else { return kept }
        return kept.compactMap { section in
            var section = section
            section.sessions = section.sessions.filter(inProject)
            return section.sessions.isEmpty ? nil : section
        }
    }

    /// The project chips after the status chips: the projects that have chats, as "infra/" in mono.
    private var projectChips: [ProjectHeader] {
        (projects.tree?.projects ?? []).filter { !$0.isNoProject && $0.sessionCount > 0 }.map(ProjectHeader.init)
    }

    /// The status chips; Unread is a filter of the model but not a chip on the board.
    private static let chips: [ChatFilter] = [.all, .waiting, .running]

    /// The status chips on show: All always, Waiting / Running when something is eligible or the chip is selected.
    private var visibleChips: [ChatFilter] {
        let rows = model.sessions
        return Self.chips.filter { chip in
            ChatFilter.chipIsVisible(
                chip,
                count: chipCount(chip, rows: rows),
                selected: filter == chip && projectFilter == nil)
        }
    }

    private func chipCount(_ chip: ChatFilter, rows: [SessionSummary]) -> Int {
        switch chip {
        case .waiting: rows.count(where: isWaiting)
        case .running: liveStatusPending ? 0 : rows.count(where: isRunning)
        default: 0
        }
    }

    var chipRow: some View {
        let rows = model.sessions
        let chips = visibleChips
        return ScrollView(.horizontal) {
            HStack(spacing: Theme.Spacing.s) {
                ForEach(chips, id: \.self) { chip in
                    let count = chipCount(chip, rows: rows)
                    let isOn = filter == chip && projectFilter == nil
                    Button {
                        projects.filter = ChatListFilter(status: chip)
                    } label: {
                        HStack(spacing: Theme.Spacing.xs + 2) {
                            if count > 0 { Circle().fill(chip == .waiting ? Theme.needsInput : Theme.working).frame(width: 8, height: 8) }
                            Text(count > 0 ? "\(chip.title) \(count)" : chip.title)
                        }
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(isOn ? Color(.systemBackground) : Theme.ink)
                            .padding(.horizontal, Theme.Spacing.m)
                            .padding(.vertical, Theme.Spacing.s)
                            .background(isOn ? Theme.ink : Theme.fill, in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                    .accessibilityIdentifier("chats.filter.\(chip.rawValue)")
                    .transition(.opacity)
                }
                ForEach(projectChips, id: \.id) { project in
                    let isOn = projectFilter == project.id
                    Button {
                        projects.filter = isOn ? ChatListFilter() : ChatListFilter(projectID: project.id)
                    } label: {
                        Text("\(project.label)/")
                            .font(Font.meta(.footnote).weight(.medium))
                            .foregroundStyle(isOn ? Color(.systemBackground) : Theme.ink)
                            .padding(.horizontal, Theme.Spacing.m)
                            .padding(.vertical, Theme.Spacing.s)
                            .background(isOn ? Theme.ink : Theme.fill, in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                    .accessibilityIdentifier("chats.filter.project.\(project.id)")
                }
            }
            .padding(.horizontal, Theme.Spacing.l)
        }
        .scrollIndicators(.hidden)
        .accessibilityIdentifier("chats.filters")
        .animation(.easeInOut(duration: 0.2), value: chips)
    }

    /// The chip leaves no chat: one row under the chips, the same in both groupings (the list, its chips and its scroll view
    /// stay the same objects, so nothing flashes when the chip is switched).
    var filterEmptyRow: some View {
        VStack(spacing: Theme.Spacing.m) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(Theme.ink3)
            Text(projectFilter == nil ? filter.emptyTitle : "No chats in \(filterTitle ?? "this project")")
                .font(.headline)
                .foregroundStyle(Theme.ink)
            if projectFilter == nil {
                Text(filter.emptyMessage)
                    .font(.subheadline)
                    .foregroundStyle(Theme.ink2)
                    .multilineTextAlignment(.center)
            }
            Button("Show All Chats") { clearFilter() }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("chats.filterEmptyClear")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Theme.Spacing.xl)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chats.filterEmpty")
    }
}
