import Foundation
import HermesCore
import Observation
import UIKit

/// State of the Bots tab: profiles from the gateway, their avatars, ordering.
@MainActor
@Observable
final class BotsViewModel {
    private(set) var bots: [BotProfile] = [] {
        didSet {
            schedulePersistLooks()
            if bots != oldValue { onRosterChanged?() }
        }
    }
    var loadState: LoadState { live.state }
    /// Decoded, downsampled avatar thumbnails by profile name, ready for the rows.
    private(set) var avatarImages: [String: UIImage] = [:] {
        didSet {
            schedulePersistLooks()
            onRosterChanged?()
        }
    }
    /// The agents or their pictures changed (the first load, a new, renamed, hidden or re-faced agent): the share sheet's
    /// snapshot follows, whichever tab is on screen (`ShareContextPublisher`).
    @ObservationIgnored var onRosterChanged: (() -> Void)?
    /// The agent list was fetched from the server (not the seeded roster of the last launch): the session's transcript cache
    /// reads each agent's Bot Chat from it (hidden sessions the chat list never reports). Cleared when the session stops.
    @ObservationIgnored var onRosterLoaded: (([BotProfile]) -> Void)?
    /// How each agent looked when the last launch saw it, by name: what rows draw until the list has loaded, so the first
    /// frame already shows the final avatar. Seeded once, synchronously, when the model is created.
    private(set) var cachedLooks: [String: AgentLookSnapshot] = [:]
    /// The agents as the last launch's Bots list drew them (texts, order, filing), read with the roster: `bots` starts as
    /// these, so the list draws live rows in the first frame (also offline). Empty on a first launch with this server.
    @ObservationIgnored private(set) var lastLaunchBots: [BotProfile] = []
    /// The agent list has loaded in this launch: from here on an agent that is not in it is unknown, not "not loaded yet".
    private(set) var hasLoadedRoster = false
    /// Set once the first screens may draw their avatars: the list loaded and every picture it announced is here (or its
    /// load failed), the load failed, or `firstPaintGrace` ran out. Lists that hold their rows back until then (a cold
    /// start with nothing cached) never show a row whose avatar then changes.
    private(set) var firstPaintReleased = false
    /// Agents whose picture is being fetched from the server.
    private(set) var pendingPhotos: Set<String> = []
    var toast: ToastMessage?
    /// The sections of the Bots tab (kept on this device; membership travels in each agent's metadata).
    let sections: BotSectionStore
    /// The section deleted last, offered back for a few seconds.
    private(set) var deletedSection: DeletedSection?
    /// Whether the dimmed "Hidden" group at the bottom of the list is open.
    var showsHidden = false

    /// A deleted section and where it stood; its members are filed under it again by `undoDeleteSection()`.
    struct DeletedSection: Equatable {
        var section: BotSection
        var index: Int
        var members: [String]
    }

    @ObservationIgnored private let gateway: any GatewayServicing
    @ObservationIgnored private let live: LiveRefresh
    /// The metadata revision each profile's avatar was requested at (`-1` without revisions), so list refreshes do not
    /// refetch images but a photo changed from another device (a new revision) is fetched again.
    @ObservationIgnored private var requestedAvatars: [String: Int] = [:]
    /// Profiles whose server-side picture is Desktop's 160 px raster of a generated face, not a photo.
    @ObservationIgnored private var faceRasters: Set<String> = []
    @ObservationIgnored private var avatarTask: Task<Void, Never>?
    @ObservationIgnored private var avatarQueue: [String] = []
    /// The bytes each `avatarImages` entry was (or is being) decoded from.
    @ObservationIgnored private var decodedSources: [String: Data] = [:]
    /// Set by pull to refresh: the next fetch asks for every picture again.
    @ObservationIgnored private var refetchAllAvatars = false
    @ObservationIgnored private let sleep: Sleep
    @ObservationIgnored private let undoWindow: Duration
    /// Sections whose delete is still clearing their members: they must not be adopted back from the agents' metadata.
    @ObservationIgnored private var pendingSectionDeletes: Set<String> = []
    /// Sections whose new name is still being stamped onto their members: a fetch in between must not take the old name back.
    @ObservationIgnored private var pendingSectionRenames: Set<String> = []
    @ObservationIgnored private var undoTask: Task<Void, Never>?
    /// Filing writes run one after the other (each reads the revision the previous one left).
    @ObservationIgnored private var writeChain: Task<Void, Never> = Task {}
    /// Where the roster and the pictures of this server are kept between launches (`nil`: nowhere, as in previews and tests).
    @ObservationIgnored private let looks: AgentLookPersistence?
    /// What is on disk, so only a change is written.
    @ObservationIgnored private var writtenRoster = AgentLookPersistence.Roster()
    /// The digest of the source bytes of each `avatarImages` entry: the same bytes arriving again change nothing on screen.
    @ObservationIgnored private var photoDigests: [String: String] = [:]
    /// Roster writes run one after the other, off the main actor.
    @ObservationIgnored private var persistChain: Task<Void, Never> = Task {}
    /// The one deferred roster write that every change since it was scheduled shares (see `schedulePersistLooks`).
    @ObservationIgnored private var persistTask: Task<Void, Never>?
    /// How long changes to the roster and the pictures are gathered before they are compared and written once.
    private static let persistDelay = Duration.milliseconds(150)
    @ObservationIgnored private var graceTask: Task<Void, Never>?
    @ObservationIgnored private let firstPaintGrace: Duration

    init(
        gateway: any GatewayServicing,
        sections: BotSectionStore = BotSectionStore(),
        looks: AgentLookPersistence? = nil,
        refreshCoalescing: Duration = .seconds(1),
        sleep: @escaping Sleep = Sleeper.real,
        now: @escaping () -> Date = Date.init,
        staleAfter: TimeInterval = 30,
        undoWindow: Duration = .seconds(8),
        firstPaintGrace: Duration = .seconds(3)
    ) {
        self.gateway = gateway
        self.sections = sections
        self.looks = looks
        self.sleep = sleep
        self.undoWindow = undoWindow
        self.firstPaintGrace = firstPaintGrace
        live = LiveRefresh(
            gateway: gateway, configuration: .init(coalescing: refreshCoalescing, staleAfter: staleAfter),
            sleep: sleep, now: now,
            isTrigger: { if case .sessionsChanged = $0 { true } else { false } }
        )
        live.fetch = { [weak self] _ in await self?.fetch() }
        seedFromDisk()
    }

    /// The last launch's roster and pictures, read before the first frame (a few small files; the pictures decode lazily).
    private func seedFromDisk() {
        guard let looks else { return }
        let stored = looks.load()
        writtenRoster = stored.roster
        cachedLooks = Dictionary(stored.roster.agents.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        lastLaunchBots = (stored.roster.rows ?? []).map { $0.profile(look: cachedLooks[$0.name]) }
        bots = lastLaunchBots
        faceRasters = Set(stored.roster.faceRasters)
        for (name, photo) in stored.roster.photos {
            guard let data = stored.photoData[name], let image = UIImage(data: data) else { continue }
            avatarImages[name] = image
            photoDigests[name] = photo.digest
        }
    }

    // MARK: Looks

    /// How an agent looks: from the loaded list, or from what the last launch saw until the list has loaded. A `nil` scope is
    /// the default agent; a `nil` result means nobody knows the agent (never seen, or deleted).
    func lookSnapshot(forProfile scope: String?) -> AgentLookSnapshot? {
        // Until the list has loaded, the seeded rows (`bots`) carry only what a row draws; the look is the cached one.
        if let scope {
            if !hasLoadedRoster, let cached = cachedLooks[scope] { return cached }
            return bots.first(where: { $0.name == scope }).map(AgentLookSnapshot.init)
        }
        if !hasLoadedRoster, let cached = cachedLooks.values.first(where: \.isDefault) { return cached }
        return bots.first(where: \.isDefault).map(AgentLookSnapshot.init)
    }

    /// What an agent is called where its chats are named or searched: its title (the default agent's own, "Hermes" until it is
    /// known), the handle for an agent nobody knows.
    func agentName(forProfile profile: String?) -> String {
        let scope = ProfileScope.normalized(profile)
        return lookSnapshot(forProfile: scope)?.title ?? scope ?? "Hermes"
    }

    /// Whether rows of these agents (`nil`: the default agent) can draw their final avatars now. A cold start with
    /// nothing cached answers no until the list and the pictures it announced have arrived (or `firstPaintReleased`), so
    /// the list shows its skeleton for that moment instead of rows whose avatars then change.
    func avatarsReady(forProfiles profiles: some Sequence<String?>) -> Bool {
        if firstPaintReleased { return true }
        for profile in profiles {
            guard let snapshot = lookSnapshot(forProfile: ProfileScope.normalized(profile)) else {
                if hasLoadedRoster { continue }  // a deleted agent: its neutral placeholder is final
                return false
            }
            if snapshot.hasPhoto, avatarImages[snapshot.name] == nil { return false }
        }
        return true
    }

    private func releaseFirstPaint() {
        firstPaintReleased = true
        graceTask?.cancel()
        graceTask = nil
    }

    private func releaseIfSettled() {
        if hasLoadedRoster, pendingPhotos.isEmpty { releaseFirstPaint() }
    }

    // MARK: Derived

    /// Visible bots in display order: pinned first, then most recent activity (a new bot counts from its creation), then name.
    var visibleBots: [BotProfile] {
        BotSections.sorted(bots.filter { !($0.meta?.hidden ?? false) })
    }

    /// Agents hidden from the list (they stay reachable from their page and under "Hidden"), by name.
    var hiddenBots: [BotProfile] { Self.hidden(bots) }

    /// The headings of the list: the user's sections in order and Unassigned last; one block holding everyone when there are
    /// no sections.
    var blocks: [BotSectionBlock] {
        BotSections.blocks(of: visibleBots, sections: sections.sections)
    }

    // MARK: Loading state

    /// The agents the loading state draws (only while pictures are on their way): the agents on hand, else sample rows (a
    /// first launch with this server).
    func placeholderBots(now: Date) -> [BotProfile] {
        bots.isEmpty ? BotsPlaceholder.samples(now: now) : bots
    }

    /// The headings of the loading state, as `blocks` lays out `placeholderBots`.
    func placeholderBlocks(_ bots: [BotProfile]) -> [BotSectionBlock] {
        BotSections.blocks(of: BotSections.sorted(bots.filter { !($0.meta?.hidden ?? false) }), sections: sections.sections)
    }

    /// The hidden agents of the loading state, as `hiddenBots` orders them.
    nonisolated static func hidden(_ bots: [BotProfile]) -> [BotProfile] {
        bots.filter { $0.meta?.hidden ?? false }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    nonisolated static func sorted(_ bots: [BotProfile]) -> [BotProfile] { BotSections.sorted(bots) }

    func avatar(for bot: BotProfile) -> UIImage? { avatarImages[bot.name] }
    func avatarImage(named name: String) -> UIImage? { avatarImages[name] }
    /// Identifies the bytes of the picture `avatarImage(named:)` shows (changes when the picture does).
    func avatarDigest(named name: String) -> String? { photoDigests[name] }

    func bot(named name: String) -> BotProfile? { bots.first { $0.name == name } }

    /// Shows an edit at once on every screen; the next fetch replaces it with what the server holds.
    func applyLocally(_ name: String, _ edit: (inout BotProfile) -> Void) {
        guard let index = bots.firstIndex(where: { $0.name == name }) else { return }
        edit(&bots[index])
    }

    /// A new photo (or `nil`: the photo was removed) for `name`, shown at once.
    func setAvatar(_ data: Data?, for name: String) async {
        requestedAvatars[name] = bot(named: name)?.metaRevision ?? -1
        faceRasters.remove(name)
        guard let data else {
            removeAvatar(name)
            return
        }
        await decode(data, for: name)
    }

    /// The agent was deleted: nothing about it stays on screen before the next fetch confirms.
    func forget(_ name: String) {
        bots.removeAll { $0.name == name }
        removeAvatar(name)
        requestedAvatars[name] = nil
        faceRasters.remove(name)
    }

    private func removeAvatar(_ name: String) {
        avatarImages[name] = nil
        decodedSources[name] = nil
        photoDigests[name] = nil
    }

    // MARK: Sections

    /// Adds a section (and files `names` under it). Blank or duplicate names add nothing.
    @discardableResult
    func createSection(named name: String, filing names: [String] = []) async -> BotSection? {
        guard let section = sections.create(name: name) else { return nil }
        if !names.isEmpty { await file(names, under: section) }
        return section
    }

    /// Files agents under `section` (`nil`: back to Unassigned). Shown at once, written one profile at a time: the section's
    /// id and name go into each agent's metadata, which is how every other client sees the same folders.
    func file(_ names: [String], under section: BotSection?) async {
        let changes: [String: JSONValue] = [
            "sectionId": section.map { .string($0.id) } ?? .null,
            "sectionName": section.map { .string($0.name) } ?? .null,
        ]
        var pending: [String] = []
        for name in names {
            guard let bot = bot(named: name) else { continue }
            if bot.meta?.sectionID == section?.id, bot.meta?.sectionName == section?.name { continue }
            pending.append(name)
            applyLocally(name) { bot in
                var meta = bot.meta ?? BotMeta()
                meta.sectionID = section?.id
                meta.sectionName = section?.name
                bot.meta = meta
            }
        }
        guard !pending.isEmpty else { return }
        await enqueue { [self] in
            var failed = false
            for name in pending {
                do {
                    if try await BotMetaWriter(gateway: gateway).write(profile: name, changes: changes) != .saved { failed = true }
                } catch {
                    failed = true
                }
            }
            if failed { toast = .error("Couldn't file every agent. Hermes did not store the change.") }
            await refresh()
        }
    }

    /// Renames a section and stamps the new name onto its members, so other clients follow.
    func renameSection(_ id: String, to name: String) async {
        guard let renamed = sections.rename(id: id, to: name) else { return }
        let members = bots.filter { $0.meta?.sectionID == id }.map(\.name)
        pendingSectionRenames.insert(id)
        await file(members, under: renamed)
        pendingSectionRenames.remove(id)
    }

    /// Deleting a section never deletes its agents: they return to Unassigned, and the delete can be undone for a moment.
    func deleteSection(_ id: String) async {
        let members = bots.filter { $0.meta?.sectionID == id }.map(\.name)
        guard let removed = sections.delete(id: id) else { return }
        pendingSectionDeletes.insert(id)
        deletedSection = DeletedSection(section: removed.section, index: removed.index, members: members)
        undoTask?.cancel()
        undoTask = Task { [weak self, sleep, undoWindow] in
            try? await sleep(undoWindow)
            guard !Task.isCancelled else { return }
            self?.deletedSection = nil
        }
        await file(members, under: nil)
        pendingSectionDeletes.remove(id)
    }

    func undoDeleteSection() async {
        guard let deleted = deletedSection else { return }
        deletedSection = nil
        undoTask?.cancel()
        undoTask = nil
        pendingSectionDeletes.remove(deleted.section.id)
        sections.restore(deleted.section, at: deleted.index)
        await file(deleted.members, under: deleted.section)
    }

    func moveSection(_ id: String, by delta: Int) { sections.move(id: id, by: delta) }

    private func enqueue(_ body: @escaping @MainActor () async -> Void) async {
        let previous = writeChain
        let task = Task { @MainActor in
            await previous.value
            await body()
        }
        writeChain = task
        await task.value
    }

    // MARK: Loading

    func start() {
        live.start()
        guard !firstPaintReleased, graceTask == nil else { return }
        // A server that does not answer must not keep the lists back for long: after the grace period rows draw with
        // what they have.
        graceTask = Task { [weak self, sleep, firstPaintGrace] in
            try? await sleep(firstPaintGrace)
            guard !Task.isCancelled else { return }
            self?.releaseFirstPaint()
        }
    }

    func stop() {
        live.stop()
        onRosterLoaded = nil
        undoTask?.cancel()
        undoTask = nil
        graceTask?.cancel()
        graceTask = nil
        avatarTask?.cancel()
        avatarTask = nil
        // Names that never got an answer are asked for again after the next start.
        for name in avatarQueue { requestedAvatars[name] = nil }
        avatarQueue.removeAll()
        pendingPhotos.removeAll()
    }

    func loadIfNeeded() async { await live.loadIfNeeded() }

    func refresh() async { await live.refresh() }

    /// Pull to refresh on the Bots tab: `refresh()` and every picture asked for again. A photo replaced on another
    /// device keeps the metadata revision when only the asset changed (the list row carries no picture version), so
    /// revisions alone would never show it; identical bytes are not decoded again.
    func pullToRefresh() async {
        refetchAllAvatars = true
        await refresh()
    }

    /// Called whenever the Bots screen appears: what is cached stays on screen and is refreshed silently when older
    /// than `staleAfter`; a failed first load is retried.
    func revalidate() async { await live.revalidate() }

    /// Resolves once the background avatar loader has drained its queue.
    func avatarLoadsFinished() async {
        await avatarTask?.value
    }

    private func fetch() async {
        let ticket = live.beginFetch()
        do {
            let profiles = try await gateway.listBots().map(normalized)
            // Custom photos ride in `ui_meta`: they are decoded before the list is published, so a row never draws its
            // photo after its first frame.
            for bot in profiles {
                if let data = Self.embeddedImage(bot) { await decode(data, for: bot.name) }
            }
            // A newer fetch already landed: this answer is older data.
            guard live.accept(ticket) else { return }
            hasLoadedRoster = true
            bots = profiles
            sections.adopt(from: profiles, excluding: pendingSectionDeletes, keeping: pendingSectionRenames)
            dropStaleAvatars(for: profiles)
            fetchAvatars(for: profiles)
            releaseIfSettled()
            onRosterLoaded?(profiles)
        } catch {
            live.fail(error, message: "Couldn't load bots", hasData: !bots.isEmpty)
        }
    }

    /// Desktop's 160 px raster of a generated face is not a photo: the agent is drawn from its look.
    private func normalized(_ profile: BotProfile) -> BotProfile {
        var bot = profile
        let isPhoto = bot.meta?.imageKind == "photo"
        if isPhoto { faceRasters.remove(bot.name) }
        if !isPhoto, let data = Self.embeddedImage(bot), AvatarThumbnail.isFaceRaster(data) {
            bot.meta?.image = nil
            faceRasters.insert(bot.name)
        }
        if !isPhoto, faceRasters.contains(bot.name) { bot.hasAvatar = false }
        return bot
    }

    /// A picture that is gone from the server (removed, replaced by a shape, agent deleted) leaves the screens.
    private func dropStaleAvatars(for profiles: [BotProfile]) {
        let withPicture = Set(profiles.filter { $0.hasAvatar || Self.embeddedImage($0) != nil }.map(\.name))
        for name in avatarImages.keys where !withPicture.contains(name) { removeAvatar(name) }
        for name in requestedAvatars.keys where !withPicture.contains(name) { requestedAvatars[name] = nil }
    }

    /// Profile pictures are fetched in the background, one at a time (custom photos come from `ui_meta` at once).
    private func fetchAvatars(for profiles: [BotProfile]) {
        let refetchAll = refetchAllAvatars
        refetchAllAvatars = false
        let pending = profiles.filter { bot in
            guard bot.hasAvatar, bot.meta?.imageKind != "shape", Self.embeddedImage(bot) == nil else { return false }
            let revision = bot.metaRevision ?? -1
            guard refetchAll || requestedAvatars[bot.name] != revision else { return false }
            guard !avatarQueue.contains(bot.name) else { return false }
            requestedAvatars[bot.name] = revision
            return true
        }
        guard !pending.isEmpty else { return }
        avatarQueue.append(contentsOf: pending.map(\.name))
        pendingPhotos.formUnion(pending.map(\.name))
        guard avatarTask == nil else { return }  // the running loader picks the new names up
        // One loader drains the queue in order; `stop()` cancels it.
        avatarTask = Task { [weak self] in
            while let self, !Task.isCancelled, !avatarQueue.isEmpty {
                let name = avatarQueue.removeFirst()
                do {
                    if let data = try await gateway.botAvatar(profile: name) { await receive(data, for: name) }
                } catch {
                    // Allow a retry on the next refresh; the placeholder stands in meanwhile.
                    requestedAvatars[name] = nil
                }
                pendingPhotos.remove(name)
                releaseIfSettled()
            }
            if !Task.isCancelled { self?.avatarTask = nil }  // a cancelled loader was already replaced by `stop()`
        }
    }

    /// A fetched picture: a face raster means "no photo" (the shape is drawn), anything else is decoded.
    private func receive(_ data: Data, for name: String) async {
        if bot(named: name)?.meta?.imageKind != "photo", AvatarThumbnail.isFaceRaster(data) {
            faceRasters.insert(name)
            applyLocally(name) { $0.hasAvatar = false }
            removeAvatar(name)
            return
        }
        await decode(data, for: name)
    }

    /// Decodes an avatar once, downsampled and off the main actor, so rows never decode in `body`. An answer for bytes
    /// that a newer photo has replaced meanwhile is dropped.
    private func decode(_ data: Data, for name: String) async {
        guard decodedSources[name] != data else { return }
        decodedSources[name] = data
        let digest = await AvatarThumbnail.digest(of: data)
        guard decodedSources[name] == data else { return }
        // The thumbnail kept from the last launch is this very picture: nothing is decoded and nothing on screen is swapped.
        if photoDigests[name] == digest, avatarImages[name] != nil { return }
        let image = await AvatarThumbnail.make(from: data)
        guard decodedSources[name] == data else { return }
        photoDigests[name] = image == nil ? nil : digest
        avatarImages[name] = image
    }

    /// Keeps the roster (every agent's look, which pictures are generated faces) and the thumbnails of this server on disk,
    /// off the main actor, whenever one of them changed. Nothing is written before the list has loaded in this launch.
    /// A list answer and every picture decoded after it change the roster one after the other: the changes of a batch are
    /// gathered for `persistDelay` and the roster is built and compared once, not once per picture.
    private func schedulePersistLooks() {
        guard looks != nil, hasLoadedRoster, persistTask == nil else { return }
        persistTask = Task { [weak self] in
            try? await Task.sleep(for: Self.persistDelay)
            guard !Task.isCancelled else { return }
            self?.persistLooksNow()
        }
    }

    private func persistLooksNow() {
        persistTask?.cancel()
        persistTask = nil
        guard let looks, hasLoadedRoster else { return }
        var photos: [String: AgentLookPersistence.Photo] = [:]
        var writes: [String: UIImage] = [:]
        for bot in bots.prefix(AgentLookPersistence.maxAgents) where photos.count < AgentLookPersistence.maxPhotos {
            guard let image = avatarImages[bot.name], let digest = photoDigests[bot.name] else { continue }
            photos[bot.name] = AgentLookPersistence.Photo(file: AgentLookPersistence.photoFile(for: bot.name), digest: digest)
            if writtenRoster.photos[bot.name]?.digest != digest { writes[bot.name] = image }
        }
        let kept = bots.prefix(AgentLookPersistence.maxAgents)
        let roster = AgentLookPersistence.Roster(
            agents: kept.map(AgentLookSnapshot.init), photos: photos, faceRasters: faceRasters.sorted(), rows: kept.map(BotRowSnapshot.init)
        )
        guard roster != writtenRoster || !writes.isEmpty else { return }
        writtenRoster = roster
        let previous = persistChain
        persistChain = Task {
            await previous.value
            await Self.write(looks, roster: roster, images: writes)
        }
    }

    @concurrent private static func write(
        _ looks: AgentLookPersistence, roster: AgentLookPersistence.Roster, images: [String: UIImage]
    ) async {
        var encoded: [String: Data] = [:]
        for (name, image) in images {
            if let data = AgentLookPersistence.encode(image) { encoded[name] = data }
        }
        await looks.save(roster, writing: encoded).value
    }

    /// Resolves once every roster write started so far is on disk (a write still gathering changes starts at once).
    func persistenceFlushed() async {
        if persistTask != nil { persistLooksNow() }
        await persistChain.value
    }

    /// Custom photos live in `ui_meta` as a data URL.
    nonisolated static func embeddedImage(_ bot: BotProfile) -> Data? {
        guard let image = bot.meta?.image, image.hasPrefix("data:"),
              let comma = image.firstIndex(of: ",")
        else { return nil }
        return Data(base64Encoded: String(image[image.index(after: comma)...]), options: .ignoreUnknownCharacters)
    }
}
