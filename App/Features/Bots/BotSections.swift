import Foundation
import HermesCore
import Observation

/// A folder the user made in the Bots tab ("Clients", "Team", …), as in Desktop.
nonisolated struct BotSection: Codable, Hashable, Identifiable {
    var id: String
    var name: String
}

/// One heading of the Bots tab and the agents filed under it. `section == nil` is "Unassigned": whatever is left.
nonisolated struct BotSectionBlock: Identifiable, Equatable {
    var section: BotSection?
    var bots: [BotProfile]

    var id: String { section?.id ?? BotSections.unassignedKey }
}

/// Pure rules of the Bots tab: ordering and the split into sections.
nonisolated enum BotSections {
    static let unassignedKey = "section:unassigned"

    /// Desktop's order: pinned first, then the newest of creation and last message, then name.
    nonisolated static func sorted(_ bots: [BotProfile]) -> [BotProfile] {
        bots.sorted { lhs, rhs in
            let lp = lhs.meta?.pinned ?? false, rp = rhs.meta?.pinned ?? false
            if lp != rp { return lp }
            let ld = lhs.activity, rd = rhs.activity
            if ld != rd {
                guard let ld else { return false }
                guard let rd else { return true }
                return ld > rd
            }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    /// Splits `bots` into the sections in their order, Unassigned last; every agent appears exactly once (one filed under a
    /// section that no longer exists lands in Unassigned, which is what makes deleting a section safe). With no sections
    /// the result is one block holding everyone: the plain list.
    nonisolated static func blocks(of bots: [BotProfile], sections: [BotSection]) -> [BotSectionBlock] {
        let ordered = sorted(bots)
        guard !sections.isEmpty else { return [BotSectionBlock(section: nil, bots: ordered)] }
        let known = Set(sections.map(\.id))
        var byID: [String: [BotProfile]] = [:]
        var loose: [BotProfile] = []
        for bot in ordered {
            if let id = bot.meta?.sectionID, known.contains(id) {
                byID[id, default: []].append(bot)
            } else {
                loose.append(bot)
            }
        }
        var blocks = sections.map { BotSectionBlock(section: $0, bots: byID[$0.id] ?? []) }
        blocks.append(BotSectionBlock(section: nil, bots: loose))
        return blocks
    }

    /// The sections other clients made: every member's metadata carries the section's id and name, so a section this device
    /// never saw is rebuilt from them (Desktop's `adoptBotSectionsFromMeta`). A known section takes its members' name when
    /// they all agree on it (a rename made elsewhere); while they disagree, or while this device is still stamping its own
    /// rename (`renaming`), the local name stays. Order stays local.
    nonisolated static func adopting(
        _ local: [BotSection], from bots: [BotProfile], excluding deleted: Set<String> = [], keeping renaming: Set<String> = []
    ) -> [BotSection] {
        var names: [String: Set<String>] = [:]
        var firstSeen: [String] = []
        for bot in bots {
            guard let id = bot.meta?.sectionID, let name = bot.meta?.sectionName?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty
            else { continue }
            if names[id] == nil { firstSeen.append(id) }
            names[id, default: []].insert(name)
        }
        let known = Set(local.map(\.id))
        let renamed = local.map { section -> BotSection in
            guard !renaming.contains(section.id), let agreed = names[section.id], agreed.count == 1, let name = agreed.first
            else { return section }
            return BotSection(id: section.id, name: name)
        }
        let added = firstSeen.filter { !known.contains($0) && !deleted.contains($0) }.compactMap { id -> BotSection? in
            guard let name = names[id]?.min() else { return nil }
            return BotSection(id: id, name: name)
        }
        return renamed + added
    }

    /// A fresh section id (Desktop's `sec-<time>-<random>` shape).
    nonisolated static func newID(now: Date = .now, random: Int = Int.random(in: 0..<1_679_616)) -> String {
        "sec-\(String(Int(now.timeIntervalSince1970 * 1000), radix: 36))-\(String(random, radix: 36))"
    }
}

/// The section list of one account, kept on the device (Desktop keeps it in its own storage too; the membership itself
/// travels in each agent's metadata).
@MainActor
@Observable
final class BotSectionStore {
    nonisolated private struct Stored: Codable {
        var sections: [BotSection]
        var collapsed: [String]
    }

    private(set) var sections: [BotSection]
    /// Headings folded by the user (section ids and `BotSections.unassignedKey`).
    private(set) var collapsed: Set<String>

    @ObservationIgnored private let storage: PerServerDefaults<Stored>?

    /// `server` nil keeps everything in memory (previews and tests).
    init(server: String? = nil, defaults: UserDefaults = .standard) {
        storage = server.map { PerServerDefaults(prefix: "botSections.", server: $0, defaults: defaults) }
        let stored = storage?.load()
        sections = stored?.sections ?? []
        collapsed = Set(stored?.collapsed ?? [])
    }

    func section(id: String) -> BotSection? { sections.first { $0.id == id } }

    func isCollapsed(_ key: String) -> Bool { collapsed.contains(key) }

    func toggleCollapsed(_ key: String) {
        if collapsed.contains(key) { collapsed.remove(key) } else { collapsed.insert(key) }
        save()
    }

    /// Adds a section; `nil` for a blank name or one that exists already (compared without case).
    func create(name: String, id: String = BotSections.newID()) -> BotSection? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let same = sections.first(where: { $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }) { return same }
        let section = BotSection(id: id, name: trimmed)
        sections.append(section)
        save()
        return section
    }

    @discardableResult
    func rename(id: String, to name: String) -> BotSection? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = sections.firstIndex(where: { $0.id == id }) else { return nil }
        sections[index].name = trimmed
        save()
        return sections[index]
    }

    /// Removes the section and tells where it was, so `restore` can put it back.
    @discardableResult
    func delete(id: String) -> (section: BotSection, index: Int)? {
        guard let index = sections.firstIndex(where: { $0.id == id }) else { return nil }
        let section = sections.remove(at: index)
        collapsed.remove(id)
        save()
        return (section, index)
    }

    func restore(_ section: BotSection, at index: Int) {
        guard !sections.contains(where: { $0.id == section.id }) else { return }
        sections.insert(section, at: min(index, sections.count))
        save()
    }

    func move(id: String, by delta: Int) {
        guard let index = sections.firstIndex(where: { $0.id == id }) else { return }
        let target = index + delta
        guard sections.indices.contains(target) else { return }
        sections.swapAt(index, target)
        save()
    }

    /// Learns the sections other clients made from the agents' metadata.
    func adopt(from bots: [BotProfile], excluding deleted: Set<String> = [], keeping renaming: Set<String> = []) {
        let next = BotSections.adopting(sections, from: bots, excluding: deleted, keeping: renaming)
        guard next != sections else { return }
        sections = next
        save()
    }

    private func save() {
        storage?.save(Stored(sections: sections, collapsed: Array(collapsed)))
    }
}
