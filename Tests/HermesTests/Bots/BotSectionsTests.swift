import Foundation
import HermesCore
import Testing
@testable import Hermes

/// Bots tab sections: the pure rules (ordering, blocks, adoption from other clients' metadata), the per-server store and
/// the writes that file agents.
@MainActor
struct BotSectionsTests {
    private func bot(
        _ name: String,
        section: String? = nil,
        sectionName: String? = nil,
        pinned: Bool = false,
        hidden: Bool = false,
        hoursAgo: Double? = nil
    ) -> BotProfile {
        BotProfile(
            name: name,
            lastSession: hoursAgo.map { BotSessionRef(id: "s-\(name)", lastActive: testNow.addingTimeInterval(-$0 * 3_600)) },
            meta: BotMeta(pinned: pinned, hidden: hidden, sectionID: section, sectionName: sectionName),
            rawMeta: .object(
                ["title": .string(name)]
                    .merging(section.map { ["sectionId": .string($0), "sectionName": .string(sectionName ?? $0)] } ?? [:]) { $1 }
            ),
            metaRevision: 1
        )
    }

    private let team = BotSection(id: "sec-a", name: "Team")
    private let clients = BotSection(id: "sec-b", name: "Clients")

    // MARK: Blocks

    @Test func withoutSectionsTheListIsOnePlainBlockInDesktopsOrder() {
        let blocks = BotSections.blocks(
            of: [bot("b", hoursAgo: 9), bot("a", pinned: true, hoursAgo: 90), bot("c", hoursAgo: 1)], sections: []
        )
        #expect(blocks.count == 1)
        #expect(blocks[0].section == nil)
        #expect(blocks[0].bots.map(\.name) == ["a", "c", "b"])
    }

    @Test func sectionsComeInOrderWithUnassignedLastAndPinnedFirstInsideEach() {
        let blocks = BotSections.blocks(
            of: [
                bot("loose", hoursAgo: 1),
                bot("x", section: "sec-b", hoursAgo: 5),
                bot("y", section: "sec-a", hoursAgo: 8),
                bot("z", section: "sec-a", pinned: true, hoursAgo: 99),
            ],
            sections: [team, clients]
        )
        #expect(blocks.map(\.id) == ["sec-a", "sec-b", BotSections.unassignedKey])
        #expect(blocks[0].bots.map(\.name) == ["z", "y"])
        #expect(blocks[1].bots.map(\.name) == ["x"])
        #expect(blocks[2].bots.map(\.name) == ["loose"])
    }

    @Test func anAgentFiledUnderAMissingSectionLandsInUnassignedInsteadOfVanishing() {
        let blocks = BotSections.blocks(of: [bot("orphan", section: "sec-gone")], sections: [team])
        #expect(blocks.last?.bots.map(\.name) == ["orphan"])
        #expect(blocks.flatMap(\.bots).count == 1)
    }

    @Test func emptySectionsKeepTheirHeading() {
        let blocks = BotSections.blocks(of: [bot("loose")], sections: [team])
        #expect(blocks.first?.section == team)
        #expect(blocks.first?.bots.isEmpty == true)
    }

    // MARK: Adoption

    @Test func sectionsAnotherClientMadeAreRebuiltFromTheirMembers() {
        let adopted = BotSections.adopting(
            [], from: [bot("a", section: "sec-a", sectionName: "Team"), bot("b", section: "sec-b", sectionName: "Clients")]
        )
        #expect(adopted == [team, clients])
    }

    @Test func aKnownSectionTakesTheMembersNameOnlyWhenTheyAgree() {
        let renamed = BotSections.adopting(
            [team], from: [bot("a", section: "sec-a", sectionName: "Crew"), bot("b", section: "sec-a", sectionName: "Crew")]
        )
        #expect(renamed == [BotSection(id: "sec-a", name: "Crew")])
        let mixed = BotSections.adopting(
            [team], from: [bot("a", section: "sec-a", sectionName: "Crew"), bot("b", section: "sec-a", sectionName: "Team")]
        )
        #expect(mixed == [team], "a re-stamp still in flight leaves the local name")
    }

    @Test func aSectionBeingDeletedIsNotAdoptedBack() {
        let adopted = BotSections.adopting([], from: [bot("a", section: "sec-a", sectionName: "Team")], excluding: ["sec-a"])
        #expect(adopted.isEmpty)
    }

    @Test func membersWithoutANameLeaveNothingToRebuild() {
        let member = BotProfile(name: "a", meta: BotMeta(sectionID: "sec-a"))
        #expect(BotSections.adopting([], from: [member]).isEmpty)
    }

    // MARK: Store

    @Test func theStoreCreatesRenamesMovesAndDeletesSections() {
        let store = BotSectionStore()
        let first = store.create(name: "  Team ", id: "sec-a")
        #expect(first == team)
        #expect(store.create(name: "team") == team, "an existing name adds nothing")
        #expect(store.create(name: "   ") == nil)
        _ = store.create(name: "Clients", id: "sec-b")

        store.move(id: "sec-b", by: -1)
        #expect(store.sections.map(\.id) == ["sec-b", "sec-a"])
        store.move(id: "sec-b", by: -1)
        #expect(store.sections.map(\.id) == ["sec-b", "sec-a"], "the first one cannot move up")

        #expect(store.rename(id: "sec-a", to: "Crew")?.name == "Crew")
        let removed = store.delete(id: "sec-b")
        #expect(removed?.index == 0)
        #expect(store.sections.map(\.id) == ["sec-a"])
        store.restore(removed!.section, at: removed!.index)
        #expect(store.sections.map(\.id) == ["sec-b", "sec-a"])
    }

    @Test func theStoreSurvivesARelaunchPerServer() {
        let suite = "BotSectionsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = BotSectionStore(server: "https://one.example", defaults: defaults)
        _ = store.create(name: "Team", id: "sec-a")
        store.toggleCollapsed("sec-a")

        let again = BotSectionStore(server: "https://one.example", defaults: defaults)
        #expect(again.sections == [team])
        #expect(again.isCollapsed("sec-a"))
        #expect(BotSectionStore(server: "https://two.example", defaults: defaults).sections.isEmpty)
    }

    // MARK: Writes

    private func makeModel(
        _ bots: [BotProfile], store: BotSectionStore = BotSectionStore()
    ) async -> (BotsViewModel, FakeGateway, ManualSleeper) {
        let gateway = FakeGateway()
        gateway.update {
            $0.bots = bots
            $0.configureResults = [.success(ProfileConfigureResult(ok: true, applied: .init(uiMeta: true)))]
        }
        let sleeper = ManualSleeper()
        let model = BotsViewModel(gateway: gateway, sections: store, sleep: sleeper.sleep)
        await model.loadIfNeeded()
        return (model, gateway, sleeper)
    }

    private func writes(_ gateway: FakeGateway) -> [(name: String, meta: JSONValue?)] {
        gateway.state.withLock { $0.configureRequests }.map { ($0.name, $0.changes.uiMeta?["hermes-bots"]) }
    }

    @Test func filingAnAgentStampsTheSectionIdAndNameIntoItsMetadataAndKeepsOtherKeys() async {
        let store = BotSectionStore()
        _ = store.create(name: "Team", id: "sec-a")
        let (model, gateway, _) = await makeModel([bot("scout")], store: store)

        await model.file(["scout"], under: team)

        let sent = writes(gateway)
        #expect(sent.map(\.name) == ["scout"])
        #expect(sent.first?.meta?["sectionId"] == .string("sec-a"))
        #expect(sent.first?.meta?["sectionName"] == .string("Team"))
        #expect(sent.first?.meta?["title"] == .string("scout"), "keys other clients wrote stay")
    }

    @Test func removingFromASectionClearsBothKeys() async {
        let (model, gateway, _) = await makeModel([bot("scout", section: "sec-a", sectionName: "Team")])
        await model.file(["scout"], under: nil)
        let meta = writes(gateway).first?.meta
        #expect(meta?["sectionId"] == nil && meta?["sectionName"] == nil)
        #expect(meta?["title"] == .string("scout"))
    }

    @Test func filingIsShownAtOnceAndSkipsAgentsAlreadyThere() async {
        let (model, gateway, _) = await makeModel([bot("scout", section: "sec-a", sectionName: "Team"), bot("scribe")])
        await model.file(["scout", "scribe"], under: team)
        #expect(writes(gateway).map(\.name) == ["scribe"], "scout was already filed under Team")
    }

    @Test func creatingASectionFromAnAgentsMenuFilesThatAgent() async {
        let (model, gateway, _) = await makeModel([bot("scout")])
        let section = await model.createSection(named: "Clients", filing: ["scout"])
        #expect(section?.name == "Clients")
        #expect(model.sections.sections.map(\.name) == ["Clients"])
        #expect(writes(gateway).first?.meta?["sectionName"] == .string("Clients"))
        #expect(await model.createSection(named: "  ") == nil)
    }

    @Test func renamingASectionRestampsItsMembers() async {
        let store = BotSectionStore()
        _ = store.create(name: "Team", id: "sec-a")
        let (model, gateway, _) = await makeModel(
            [bot("scout", section: "sec-a", sectionName: "Team"), bot("scribe", section: "sec-a", sectionName: "Team"), bot("ledger")],
            store: store
        )
        await model.renameSection("sec-a", to: "Crew")
        #expect(model.sections.sections.first?.name == "Crew")
        #expect(Set(writes(gateway).map(\.name)) == ["scout", "scribe"])
        #expect(writes(gateway).allSatisfy { $0.meta?["sectionName"] == .string("Crew") })
    }

    @Test func deletingASectionNeverDeletesAgentsAndCanBeUndone() async {
        let store = BotSectionStore()
        _ = store.create(name: "Team", id: "sec-a")
        let (model, gateway, _) = await makeModel([bot("scout", section: "sec-a", sectionName: "Team")], store: store)
        // What the server holds once the writes landed (the fake does not store them).
        gateway.update { $0.bots = [bot("scout")] }
        await model.deleteSection("sec-a")
        #expect(model.sections.sections.isEmpty)
        #expect(model.bots.map(\.name) == ["scout"], "the agent stays")
        #expect(model.bot(named: "scout")?.meta?.sectionID == nil)
        #expect(model.deletedSection?.section == team)
        #expect(writes(gateway).first?.meta?["sectionId"] == nil)

        await model.undoDeleteSection()
        #expect(model.sections.sections == [team])
        #expect(model.deletedSection == nil)
        #expect(writes(gateway).last?.meta?["sectionId"] == .string("sec-a"))
    }

    @Test func theUndoOfferExpires() async {
        let store = BotSectionStore()
        _ = store.create(name: "Team", id: "sec-a")
        let (model, _, sleeper) = await makeModel([bot("scout", section: "sec-a", sectionName: "Team")], store: store)
        await model.deleteSection("sec-a")
        #expect(model.deletedSection != nil)
        #expect(await eventually { sleeper.pendingCount == 1 })
        sleeper.releaseAll()
        #expect(await eventually { model.deletedSection == nil })
    }

    @Test func aFetchAdoptsSectionsOtherClientsMade() async {
        let (model, _, _) = await makeModel([bot("scout", section: "sec-x", sectionName: "Ops")])
        #expect(model.sections.sections == [BotSection(id: "sec-x", name: "Ops")])
        #expect(model.blocks.map(\.id) == ["sec-x", BotSections.unassignedKey])
    }

    @Test func hiddenAgentsLeaveTheBlocksAndListUnderHidden() async {
        let (model, _, _) = await makeModel([bot("shown"), bot("secret", hidden: true), bot("also", hidden: true)])
        #expect(model.blocks.flatMap(\.bots).map(\.name) == ["shown"])
        #expect(model.hiddenBots.map(\.name) == ["also", "secret"])
    }
}
