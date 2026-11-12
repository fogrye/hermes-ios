import HermesCore
import SwiftUI
import UIKit

/// Where a room is on the navigation stack. `RoomRow`s of the Bots tab push it; the destination builds a `RoomViewModel`
/// from a `RoomsEnvironment`.
struct RoomRoute: Hashable {
    /// The room as the list knew it; the screen refreshes it on open.
    var room: HostedRoom

    var roomID: String { room.roomID }
}

/// The last log each room showed, so reopening a room paints its transcript in the first frame of the push instead of a
/// spinner that is replaced when the first `groups.log` answer lands.
@MainActor
final class RoomLogCache {
    private var entries: [String: (events: [RoomEvent], cursor: Int?)] = [:]

    func entry(for roomID: String) -> (events: [RoomEvent], cursor: Int?)? { entries[roomID] }

    func store(_ events: [RoomEvent], cursor: Int?, for roomID: String) { entries[roomID] = (events, cursor) }

    func remove(roomID: String) { entries[roomID] = nil }
}

/// Everything the room screens need that does not come from the room itself, so they can be built without an
/// `AppSession`: the gateway's room calls and the Bots list (for the members' names and faces).
struct RoomsEnvironment {
    var service: any RoomServicing
    var bots: BotsViewModel
    var sleep: Sleep = Sleeper.real
    var cache = RoomLogCache()
    var now: @Sendable () -> Date = Date.init
    /// Where the reader left each group chat (see `TranscriptPositionStore`); the session's own store.
    var positions = TranscriptPositionStore()

    var resolver: RoomMemberResolver { RoomMemberResolver(bots: bots) }

    func makeRoomsViewModel() -> RoomsViewModel {
        RoomsViewModel(service: service, resolver: resolver, sleep: sleep, now: now, cache: cache)
    }

    func makeRoomViewModel(for route: RoomRoute, onDisbanded: @escaping @MainActor () -> Void = {}) -> RoomViewModel {
        RoomViewModel(
            room: route.room, service: service, resolver: resolver, sleep: sleep, now: now, cache: cache, positions: positions,
            onDisbanded: onDisbanded
        )
    }

    func makeNewRoomViewModel(onCreated: @escaping @MainActor (HostedRoom) -> Void) -> NewRoomViewModel {
        NewRoomViewModel(service: service, bots: bots, onCreated: onCreated)
    }
}

/// Names and faces of room members, as the Bots list shows the same agents. A member whose bot the list does not hold
/// (hidden, deleted, not loaded yet) falls back to its handle and a face derived from the profile name.
struct RoomMemberResolver {
    var bots: BotsViewModel?

    @MainActor
    func title(for member: RoomMember) -> String {
        if let bot = bots?.bot(named: member.profile) { return bot.title }
        return member.displayName ?? member.handle
    }

    @MainActor
    func look(for member: RoomMember) -> AvatarLook {
        if let bot = bots?.bot(named: member.profile) { return AvatarLook(bot) }
        return AvatarLook(shape: AvatarShape(wire: nil, name: member.profile), color: nil, seed: member.profile)
    }

    @MainActor
    func image(for member: RoomMember) -> UIImage? { bots?.avatarImage(named: member.profile) }
}

/// An avatar of a room member.
struct MemberAvatar: View {
    var member: RoomMember
    var resolver: RoomMemberResolver
    var size: CGFloat = 32

    var body: some View {
        AvatarView(name: resolver.title(for: member), image: resolver.image(for: member), look: resolver.look(for: member), size: size)
            .accessibilityHidden(true)
    }
}
