import Foundation
import HermesCore

/// The words of the room screen: notices between the messages and the header's status line.
extension RoomViewModel {
    /// The member whose newest message asks the user something (`@user`), while that waits for an answer.
    var askingMember: RoomMember? {
        guard transcript.needsYou else { return nil }
        for case let .member(message) in transcript.items.reversed() { return room.member(id: message.memberID) }
        return nil
    }

    private func name(of memberID: String) -> String {
        room.member(id: memberID).map(title(for:)) ?? memberID
    }

    private func names(_ memberIDs: [String]) -> String {
        let titles = memberIDs.map(name(of:))
        switch titles.count {
        case 0: return ""
        case 1: return titles[0]
        default: return titles.dropLast().joined(separator: ", ") + " and " + titles[titles.count - 1]
        }
    }

    /// One line for a system row.
    func text(for notice: RoomNotice) -> String {
        switch notice.kind {
        case let .memberFailed(memberID, reason):
            let who = name(of: memberID)
            return reason.map { "\(who) couldn't answer: \($0)" } ?? "\(who) couldn't answer."
        case .stopped:
            return "Stopped. Mention a member to wake it, or @all for everyone."
        case let .paused(reasonCode):
            return reasonCode == "max_rounds" ? "Paused after \(driver?.maxRounds ?? 3) rounds." : "Paused: the members reached the message limit."
        case .continued:
            return "Continued."
        case let .assigned(memberIDs):
            return "Assigned to \(names(memberIDs))."
        case let .renamed(name):
            return "Renamed to “\(name)”."
        case .contextChanged:
            return "Purpose or notes updated."
        case .membersChanged:
            return "Members changed."
        case .disbanded:
            return "This group chat was disbanded."
        }
    }

    /// Whether a notice is a problem (drawn in red).
    func isProblem(_ notice: RoomNotice) -> Bool {
        if case .memberFailed = notice.kind { true } else { false }
    }

    /// The state the header says under the title (nothing while the room is idle): a lost connection first, then what waits
    /// for the user, then what the members do (counted from the earliest start among those working), a paused room.
    func headerState(connection: ConnectionStatus.Display?) -> ChatHeaderState {
        if isGone { return .disbanded }
        let busy = workingMembers
        let since = busy.compactMap { status -> Date? in
            if case let .working(_, since) = status.kind { since } else { nil }
        }.min()
        let state = ChatHeaderState.of(
            awaitingInput: !approvals.isEmpty || askingMember != nil, running: !busy.isEmpty, since: since, connection: connection
        )
        return state == .idle && pause != nil ? .paused : state
    }

    /// The text under a member's name while it works: "using terminal", "thinking".
    func activity(of status: RoomMemberStatus) -> String {
        switch status.kind {
        case let .working(tool, _): tool.map { "is using \($0)" } ?? "is thinking"
        case .queued: "is waiting for a turn"
        case let .failed(reason): "failed: \(reason)"
        case .idle: ""
        }
    }
}
