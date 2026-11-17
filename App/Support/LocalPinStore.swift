import Foundation
import HermesCore
import Observation

/// Pins of one account (server), kept on the device. Hermes Desktop keeps its pins in its own local storage and a
/// dashboard may refuse the pin request (a session owned by someone else answers 403), so the app cannot rely on the
/// server flag: a row counts as pinned when the server says so **or** it is pinned here, and pinning or unpinning
/// changes this store first. The server request that follows is best effort (`setPinned(_:id:profile:syncingWith:)`)
/// and its failure is silent.
///
/// Unpinning a row the server still reports as pinned records an *override* so the row stays unpinned in the UI even
/// when the server refuses the request. An override ends once a server fetch shows the row unpinned (`reconcile`), so a
/// pin made later on the server or in Desktop is not hidden for good, and a new local pin clears it.
@MainActor
@Observable
final class LocalPinStore {
    /// A pin target: the stored session id within its profile (`""` = the server's default profile). Keys written
    /// before profiles were merged decode with `"default"` normalized to `""`.
    typealias Key = SessionKey

    nonisolated private struct Stored: Codable {
        var pinned: [Key]
        var overrides: [Key]
    }

    /// Pinned here, oldest pin first (the newest pin is last, like Desktop's `$pinnedSessionIds`).
    private(set) var pinned: [Key]
    /// Rows to show unpinned although the server may still report them as pinned.
    private(set) var overrides: Set<Key>

    @ObservationIgnored private let storage: PerServerDefaults<Stored>

    /// `server` is the account's base URL (`ServerAddress.description`): every account keeps its own pins.
    init(server: String, defaults: UserDefaults) {
        storage = PerServerDefaults(prefix: "pins.", server: server, defaults: defaults)
        let stored = storage.load()
        pinned = stored?.pinned ?? []
        overrides = Set(stored?.overrides ?? [])
    }

    // MARK: Reading

    /// The pinned state the UI shows: the server flag or a local pin, unless the user unpinned the row since.
    func effectivePinned(_ session: SessionSummary) -> Bool {
        let key = Key(session)
        if overrides.contains(key) { return false }
        return session.pinned || pinned.contains(key)
    }

    /// `session` with its `pinned` flag replaced by the effective one.
    func applying(to session: SessionSummary) -> SessionSummary {
        var row = session
        row.pinned = effectivePinned(session)
        return row
    }

    /// Rows (with effective flags, see `applying(to:)`) in display order: locally pinned rows first, the most recent
    /// pin first, then server-only pins in the order given, then everything else in the order given.
    func ordered(_ rows: [SessionSummary]) -> [SessionSummary] {
        var local: [(rank: Int, row: SessionSummary)] = []
        var serverOnly: [SessionSummary] = []
        var rest: [SessionSummary] = []
        for row in rows {
            guard row.pinned else {
                rest.append(row)
                continue
            }
            if let rank = pinned.lastIndex(of: Key(row)) {
                local.append((rank, row))
            } else {
                serverOnly.append(row)
            }
        }
        local.sort { $0.rank > $1.rank }
        return local.map(\.row) + serverOnly + rest
    }

    // MARK: Changing

    /// Pins or unpins locally, at once. A new pin goes to the end of the order and clears an override; an unpin
    /// records an override (it ends with the next server fetch that shows the row unpinned).
    func setPinned(_ isPinned: Bool, id: String, profile: String?) {
        let key = Key(id: id, profile: profile)
        pinned.removeAll { $0 == key }
        if isPinned {
            pinned.append(key)
            overrides.remove(key)
        } else {
            overrides.insert(key)
        }
        save()
    }

    /// Local change first (the source of truth for the UI), then a best-effort server request. A failed request is
    /// neither shown nor undone.
    func setPinned(_ isPinned: Bool, id: String, profile: String?, syncingWith dashboard: any DashboardServicing) async {
        setPinned(isPinned, id: id, profile: profile)
        do {
            try await dashboard.setPinned(isPinned, sessionID: id, profile: profile)
        } catch {
            AppLog.pins.debug("Server pin request failed (kept locally): \(String(describing: error), privacy: .private)")
        }
    }

    /// The session is gone (deleted or archived): nothing about it is kept.
    func forget(_ key: Key) {
        let before = (pinned.count, overrides.count)
        pinned.removeAll { $0 == key }
        overrides.remove(key)
        if (pinned.count, overrides.count) != before { save() }
    }

    /// Server rows were fetched: an override of a row the server reports unpinned has done its job.
    func reconcile(with serverRows: [SessionSummary]) {
        guard !overrides.isEmpty else { return }
        let confirmed = serverRows.filter { !$0.pinned }.map(Key.init)
        let remaining = overrides.subtracting(confirmed)
        guard remaining != overrides else { return }
        overrides = remaining
        save()
    }

    private func save() {
        storage.save(Stored(pinned: pinned, overrides: overrides.sorted { ($0.profile, $0.id) < ($1.profile, $1.id) }))
    }
}
