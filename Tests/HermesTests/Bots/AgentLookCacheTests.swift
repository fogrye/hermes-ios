import Foundation
import HermesCore
import SwiftUI
import Testing
import UIKit
@testable import Hermes

/// The agent roster kept between launches: the first frame of Chats, Bots and Schedules draws the final avatar.
@MainActor
struct AgentLookCacheTests {
    private let server = "https://hermes.example"

    private func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("agentlooks-\(UUID().uuidString)", isDirectory: true)
    }

    private func roster() -> [BotProfile] {
        [
            BotProfile(name: "default", isDefault: true, meta: BotMeta(color: "#E11D48", shape: "circle", custom: true)),
            BotProfile(name: "drop", meta: BotMeta(color: "#7C3AED", title: "Drop Agent", shape: "drop", custom: true)),
            BotProfile(name: "emoji", meta: BotMeta(color: "#0D9488", shape: "hexagon", emoji: "🔎")),
            BotProfile(name: "face", meta: BotMeta(shape: "blobatar:ab12:organic")),
            BotProfile(name: "photo", hasAvatar: true, meta: BotMeta(imageKind: "photo")),
        ]
    }

    private func makeModel(
        _ bots: [BotProfile], directory: URL, sleeper: ManualSleeper = ManualSleeper(), persisting: Bool = true
    ) -> (BotsViewModel, FakeGateway) {
        let gateway = FakeGateway()
        gateway.update { $0.bots = bots }
        let looks = persisting ? AgentLookPersistence(server: server, directory: directory) : nil
        return (BotsViewModel(gateway: gateway, looks: looks, sleep: sleeper.sleep), gateway)
    }

    /// A PNG of exactly `side` × `side` pixels in `color`.
    private static func pixelPNG(side: CGFloat, color: UIColor = .systemPink) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).pngData { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
    }

    private func loaded(_ model: BotsViewModel) async {
        await model.loadIfNeeded()
        await model.avatarLoadsFinished()
        await model.persistenceFlushed()
    }

    // MARK: Snapshot

    @Test func aSnapshotSurvivesJSONAndDrawsTheSameLookAsItsAgent() throws {
        for bot in roster() {
            let snapshot = AgentLookSnapshot(bot)
            let decoded = try JSONDecoder().decode(AgentLookSnapshot.self, from: JSONEncoder().encode(snapshot))
            #expect(decoded == snapshot)
            #expect(AvatarLook(decoded) == AvatarLook(bot), "\(bot.name) draws the same from the snapshot")
        }
        let hermes = AgentLookSnapshot(BotProfile(name: "default", isDefault: true))
        #expect(hermes.title == "Hermes")
        #expect(AvatarLook(hermes).shape == .squircle, "an uncustomised Hermes is the violet squircle")
        let photo = AgentLookSnapshot(roster()[4])
        #expect(photo.hasPhoto && AvatarLook(photo).shape == .squircle)
    }

    // MARK: Seeding

    @Test func aRelaunchDrawsEveryAgentsFinalLookBeforeTheListLoads() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (first, _) = makeModel(roster(), directory: directory)
        await loaded(first)

        let (second, gateway) = makeModel(roster(), directory: directory)
        #expect(second.bots.map(\.name) == first.bots.map(\.name) && second.loadState == .idle, "last launch's rows, list still to load")
        #expect(!second.hasLoadedRoster)
        for name in ["drop", "emoji", "face", "photo", nil] {
            #expect(second.avatarBadge(forProfile: name) == first.avatarBadge(forProfile: name), "\(name ?? "default") is final at once")
        }
        let drop = second.avatarBadge(forProfile: "drop")
        #expect(drop.shape == .drop && drop.color != nil && drop.name == "Drop Agent" && !drop.placeholder)
        #expect(second.avatarBadge(forProfile: nil).color == AvatarLook(roster()[0]).color, "Hermes keeps its customised color")
        #expect(gateway.calls.isEmpty, "seeding talks to nobody")
    }

    @Test func aPhotoThumbnailIsSeededAndNeverSwappedForTheSameBytes() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let bytes = Self.pixelPNG(side: 512)
        let (first, firstGateway) = makeModel(roster(), directory: directory)
        firstGateway.update { $0.avatars["photo"] = bytes }
        await loaded(first)
        let original = try #require(first.avatarImage(named: "photo"))
        #expect(max(original.size.width, original.size.height) * original.scale <= 256)

        let (second, gateway) = makeModel(roster(), directory: directory)
        gateway.update { $0.avatars["photo"] = bytes }
        let seeded = try #require(second.avatarImage(named: "photo"), "the thumbnail is there before any request")
        #expect(second.avatarBadge(forProfile: "photo").image === seeded && second.avatarBadge(forProfile: "photo").hasPhoto)
        await loaded(second)
        #expect(second.avatarImage(named: "photo") === seeded, "the same picture arriving again changes nothing on screen")
    }

    @Test func aChangedPhotoReplacesTheSeededThumbnail() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (first, firstGateway) = makeModel(roster(), directory: directory)
        firstGateway.update { $0.avatars["photo"] = Self.pixelPNG(side: 300, color: .systemPink) }
        await loaded(first)

        let (second, gateway) = makeModel(roster(), directory: directory)
        gateway.update { $0.avatars["photo"] = Self.pixelPNG(side: 300, color: .systemTeal) }
        let seeded = try #require(second.avatarImage(named: "photo"))
        await loaded(second)
        let current = try #require(second.avatarImage(named: "photo"))
        #expect(current !== seeded, "another picture is a real change")

        let (third, _) = makeModel(roster(), directory: directory)
        #expect(third.avatarImage(named: "photo") != nil, "and it is the one kept for the next launch")
    }

    @Test func aLookChangedOnTheServerUpdatesInPlaceAndAnUnchangedOneDoesNot() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (first, _) = makeModel(roster(), directory: directory)
        await loaded(first)

        var changed = roster()
        changed[1].meta?.shape = "hexagon"
        changed[1].meta?.color = "#DC2626"
        let (second, _) = makeModel(changed, directory: directory)
        let dropBefore = second.avatarBadge(forProfile: "drop")
        let emojiBefore = second.avatarBadge(forProfile: "emoji")
        #expect(dropBefore.shape == .drop, "until the list answers, the last seen look")
        await second.loadIfNeeded()
        let dropAfter = second.avatarBadge(forProfile: "drop")
        #expect(dropAfter.shape == .hexagon && dropAfter != dropBefore, "a look that truly changed is replaced")
        #expect(second.avatarBadge(forProfile: "emoji") == emojiBefore, "an unchanged one is identical, so nothing redraws")
    }

    @Test func anAgentNeverSeenIsANeutralShapeWithoutInitials() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, _) = makeModel(roster(), directory: directory)
        let badge = model.avatarBadge(forProfile: "ghost")
        #expect(badge.placeholder && badge.color == nil && badge.emoji == nil && !badge.hasPhoto)
        #expect(badge.shape == AvatarShape.defaultShape(for: "ghost"), "the shape class its name gives it")

        let empty = makeModel([], directory: makeDirectory(), persisting: false).0
        #expect(empty.avatarBadge(forProfile: nil) == .hermes, "an unseen default agent is the stock Hermes")
    }

    @Test func anAgentThatIsGoneAfterTheListLoadedIsNotDrawnFromTheOldCache() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (first, _) = makeModel(roster(), directory: directory)
        await loaded(first)

        let (second, _) = makeModel(Array(roster().prefix(1)), directory: directory)
        #expect(!second.avatarBadge(forProfile: "drop").placeholder, "known from the last launch while loading")
        await loaded(second)
        #expect(second.avatarBadge(forProfile: "drop").placeholder, "deleted elsewhere: neutral, not a stale look")
        let (third, _) = makeModel([], directory: directory)
        #expect(third.avatarBadge(forProfile: "drop").placeholder, "and the roster on disk forgot it")
    }

    @Test func generatedFaceRastersAreRememberedSoTheNextLaunchNeverTakesThemForPhotos() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let face = BotProfile(name: "face", hasAvatar: true, meta: BotMeta(shape: "blobatar:ab12:organic"))
        let (first, firstGateway) = makeModel([face], directory: directory)
        firstGateway.update { $0.avatars["face"] = Self.pixelPNG(side: 160) }
        await loaded(first)
        #expect(!first.avatarBadge(forProfile: "face").hasPhoto)

        let (second, gateway) = makeModel([face], directory: directory)
        gateway.update { $0.avatars["face"] = Self.pixelPNG(side: 160) }
        #expect(!second.avatarBadge(forProfile: "face").hasPhoto, "a face from the first frame")
        await second.loadIfNeeded()
        await second.avatarLoadsFinished()
        #expect(!second.bots[0].hasAvatar, "a list that still says has_avatar does not bring the picture back")
        #expect(!second.avatarBadge(forProfile: "face").hasPhoto)
        #expect(!gateway.calls.contains { $0.hasPrefix("botAvatar") }, "its picture is not fetched again")
    }

    // MARK: First-paint gate

    @Test func rowsWaitForAnUnknownAgentAndForItsPhotoOnAColdStart() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, gateway) = makeModel(roster(), directory: directory)
        gateway.update { $0.avatars["photo"] = Self.pixelPNG(side: 64) }
        #expect(!model.avatarsReady(forProfiles: ["drop"]), "never seen, list not loaded")
        #expect(!model.avatarsReady(forProfiles: [nil]), "not even Hermes: its color may be customised")
        #expect(model.avatarsReady(forProfiles: [String?]()), "no rows, nothing to wait for")
        #expect(!model.firstPaintReleased)

        await model.loadIfNeeded()
        #expect(model.avatarsReady(forProfiles: ["drop", "emoji", nil]), "the list answered for them")
        #expect(!model.avatarsReady(forProfiles: ["photo"]) || model.avatarImage(named: "photo") != nil, "a photo row waits")
        await model.avatarLoadsFinished()
        #expect(model.avatarsReady(forProfiles: ["photo", "ghost"]), "a deleted agent's placeholder is final")
        #expect(model.firstPaintReleased)
    }

    @Test func aWarmCacheNeedsNoWaitAndANewAgentStillDoes() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (first, firstGateway) = makeModel(roster(), directory: directory)
        firstGateway.update { $0.avatars["photo"] = Self.pixelPNG(side: 64) }
        await loaded(first)

        let (second, _) = makeModel(roster(), directory: directory)
        #expect(second.avatarsReady(forProfiles: ["drop", "emoji", "face", "photo", nil]), "everything is known before the first frame")
        #expect(!second.avatarsReady(forProfiles: ["newcomer"]), "an agent created elsewhere since waits for the list")
    }

    @Test func theFirstPaintGraceReleasesTheRowsWhenTheServerDoesNotAnswer() async {
        let sleeper = ManualSleeper()
        let (model, _) = makeModel([], directory: makeDirectory(), sleeper: sleeper, persisting: false)
        model.start()
        #expect(await eventually { sleeper.requestedDurations.contains(.seconds(3)) })
        #expect(!model.avatarsReady(forProfiles: ["drop"]))
        sleeper.releaseAll()
        #expect(await eventually { model.firstPaintReleased })
        #expect(model.avatarsReady(forProfiles: ["drop"]), "after the grace period rows draw what they have")
        model.stop()
    }

    // MARK: Persistence

    @Test func nothingIsWrittenBeforeTheListLoadedAndAFailedLoadWritesNothing() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, gateway) = makeModel(roster(), directory: directory)
        gateway.update { $0.listBotsError = GatewayError.notConnected }
        await model.loadIfNeeded()
        await model.persistenceFlushed()
        #expect(AgentLookPersistence(server: server, directory: directory).load().roster.agents.isEmpty)
    }

    @Test func aDeletedAgentLeavesTheDisk() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, gateway) = makeModel(roster(), directory: directory)
        gateway.update { $0.avatars["photo"] = Self.pixelPNG(side: 64) }
        await loaded(model)
        let persistence = AgentLookPersistence(server: server, directory: directory)
        #expect(persistence.load().photoData["photo"] != nil)

        model.forget("photo")
        await model.persistenceFlushed()
        let stored = persistence.load()
        #expect(!stored.roster.agents.contains { $0.name == "photo" } && stored.photoData["photo"] == nil)
        let files = try FileManager.default.contentsOfDirectory(atPath: try #require(persistence.directory).path)
        #expect(files.sorted() == ["roster.json"], "no orphan file")
    }

    @Test func theFilesAreBoundedPerServerAndEraseable() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = AgentLookPersistence(server: server, directory: directory)
        let many = (0..<(AgentLookPersistence.maxAgents + 10)).map { AgentLookSnapshot(name: "a\($0)", title: "A\($0)") }
        var photos: [String: AgentLookPersistence.Photo] = [:]
        var data: [String: Data] = [:]
        for index in 0..<(AgentLookPersistence.maxPhotos + 4) {
            let name = "a\(index)"
            photos[name] = AgentLookPersistence.Photo(file: AgentLookPersistence.photoFile(for: name), digest: "d\(index)")
            data[name] = Data(repeating: 1, count: 100)
        }
        let oversize = "a\(AgentLookPersistence.maxPhotos + 8)"
        photos[oversize] = AgentLookPersistence.Photo(file: AgentLookPersistence.photoFile(for: oversize), digest: "big")
        data[oversize] = Data(count: AgentLookPersistence.maxPhotoBytes + 1)
        await persistence.save(AgentLookPersistence.Roster(agents: many, photos: photos), writing: data).value

        let stored = persistence.load()
        #expect(stored.roster.agents.count == AgentLookPersistence.maxAgents)
        #expect(stored.photoData.count == AgentLookPersistence.maxPhotos && stored.roster.photos.count == AgentLookPersistence.maxPhotos)
        #expect(stored.photoData[oversize] == nil, "a thumbnail over the size cap is not kept")
        #expect(AgentLookPersistence(server: "https://other.example", directory: directory).load().roster.agents.isEmpty, "per server")

        await persistence.erase().value
        #expect(persistence.load().roster.agents.isEmpty)
    }

    @Test func anUnreadableOrForeignRosterFileLoadsAsEmpty() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = AgentLookPersistence(server: server, directory: directory)
        await persistence.save(AgentLookPersistence.Roster(agents: [AgentLookSnapshot(name: "a", title: "A")]), writing: [:]).value
        let url = try #require(persistence.directory).appendingPathComponent("roster.json")
        try Data("not json".utf8).write(to: url)
        #expect(persistence.load().roster.agents.isEmpty)
        try Data(#"{"version":99,"agents":[],"photos":{},"faceRasters":[]}"#.utf8).write(to: url)
        #expect(persistence.load().roster == AgentLookPersistence.Roster())
    }
}
