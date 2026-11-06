import Foundation
import HermesCore
import Observation

/// "New Group Chat": pick two to six bots, name the room, create it.
@MainActor
@Observable
final class NewRoomViewModel {
    nonisolated static let minMembers = 2
    nonisolated static let maxMembers = 6
    nonisolated static let maxNameLength = 80

    var name = ""
    /// Profile names of the picked bots, in the order they were picked.
    private(set) var picked: [String] = []
    private(set) var isCreating = false
    var toast: ToastMessage?
    private(set) var created: HostedRoom?

    let bots: BotsViewModel

    @ObservationIgnored private let service: any RoomServicing
    @ObservationIgnored private let onCreated: @MainActor (HostedRoom) -> Void
    @ObservationIgnored private let makeID: @Sendable () -> String

    init(
        service: any RoomServicing,
        bots: BotsViewModel,
        onCreated: @escaping @MainActor (HostedRoom) -> Void,
        makeID: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }
    ) {
        self.service = service
        self.bots = bots
        self.onCreated = onCreated
        self.makeID = makeID
    }

    // MARK: Picking

    /// The bots a room can seat: every visible one, in the Bots tab's order.
    var candidates: [BotProfile] { bots.visibleBots }

    func isPicked(_ bot: BotProfile) -> Bool { picked.contains(bot.name) }

    /// The room is full: only picked bots can be toggled.
    var isFull: Bool { picked.count >= Self.maxMembers }

    func canToggle(_ bot: BotProfile) -> Bool { isPicked(bot) || !isFull }

    func toggle(_ bot: BotProfile) {
        if let index = picked.firstIndex(of: bot.name) {
            picked.remove(at: index)
        } else if !isFull {
            picked.append(bot.name)
        }
    }

    var pickedBots: [BotProfile] { picked.compactMap { bots.bot(named: $0) } }

    // MARK: Name

    /// What the room is called when the user types nothing: its members' names.
    var suggestedName: String {
        let titles = pickedBots.map(\.title)
        guard !titles.isEmpty else { return "" }
        let joined = titles.joined(separator: ", ")
        return joined.count <= Self.maxNameLength ? joined : String(joined.prefix(Self.maxNameLength - 1)) + "…"
    }

    var effectiveName: String {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? suggestedName : String(typed.prefix(Self.maxNameLength))
    }

    // MARK: Creating

    var membersHint: String {
        switch picked.count {
        case 0: "Pick \(Self.minMembers) to \(Self.maxMembers) bots."
        case 1: "Pick at least one more bot."
        default: "\(picked.count) bots"
        }
    }

    var canCreate: Bool {
        !isCreating && (Self.minMembers...Self.maxMembers).contains(picked.count) && !effectiveName.isEmpty
    }

    /// The roster `groups.create` takes: the profile doubles as the member id; the primary bot answers to `@hermes`.
    var roster: [RoomMemberDraft] {
        picked.map { RoomMemberDraft(profile: $0, handle: RoomMemberDraft.handle(forProfile: $0)) }
    }

    /// Creates the room; `true` when it exists (`created`). The id is minted once per attempt series, so a retry after an
    /// uncertain answer cannot create two rooms.
    @discardableResult
    func create() async -> Bool {
        guard canCreate else { return false }
        isCreating = true
        defer { isCreating = false }
        let id = attemptID ?? makeID()
        attemptID = id
        do {
            let room = try await service.createRoom(id: id, name: effectiveName, members: roster)
            created = room
            attemptID = nil
            onCreated(room)
            return true
        } catch {
            if case GatewayError.rpc = error { attemptID = nil }
            toast = .error(Self.message(for: error))
            return false
        }
    }

    /// Set once an attempt was made, cleared when it ends in a room; a refused roster starts over with a new id.
    @ObservationIgnored private var attemptID: String?

    private static func message(for error: any Error) -> String {
        if case let GatewayError.rpc(_, message) = error { return "The gateway refused the group chat: \(message)" }
        return ErrorText.describe(error, subject: "group chat")
    }
}
