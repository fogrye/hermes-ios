import Foundation
import HermesCore
import Testing
@testable import Hermes

/// The look of an agent as the agent page and the New Agent sheet edit it: shape, color, emoji, section, and what they
/// write into `ui_meta["hermes-bots"]`.
@MainActor
struct AgentLookTests {
    private struct Harness {
        let page: AgentPageViewModel
        let gateway: FakeGateway
        let bots: BotsViewModel
    }

    private func makeHarness(
        raw: JSONValue? = .object(["title": .string("Scout")]), store: BotSectionStore = BotSectionStore()
    ) async -> Harness {
        let gateway = FakeGateway()
        let dashboard = FakeDashboard()
        gateway.update {
            $0.bots = [
                AgentPageViewModelTests.bot("default", isDefault: true),
                AgentPageViewModelTests.bot("scout", raw: raw, revision: 3),
            ]
            $0.configureResults = [.success(ProfileConfigureResult(ok: true, applied: .init(uiMeta: true)))]
        }
        let bots = BotsViewModel(gateway: gateway, sections: store)
        await bots.loadIfNeeded()
        let page = AgentPageViewModel(
            name: "scout", gateway: gateway, dashboard: dashboard, bots: bots, catalog: ModelCatalog(dashboard: dashboard),
            filter: .ephemeral()
        )
        return Harness(page: page, gateway: gateway, bots: bots)
    }

    private func lastMeta(_ gateway: FakeGateway) -> JSONValue? {
        gateway.state.withLock { $0.configureRequests.last?.changes.uiMeta?["hermes-bots"] }
    }

    // MARK: Page

    @Test func pickingAShapeWritesItAndMarksTheLookCustom() async {
        let h = await makeHarness()
        await h.page.setShape(.hexagon)
        #expect(lastMeta(h.gateway)?["shape"] == .string("hexagon"))
        #expect(lastMeta(h.gateway)?["custom"] == .bool(true))
        #expect(lastMeta(h.gateway)?["title"] == .string("Scout"), "other keys stay")
        #expect(h.gateway.state.withLock { $0.configureRequests.last?.changes.uiMetaExpectedRevisions } == ["hermes-bots": 3])
    }

    @Test func aGeneratedFaceIsStoredAsBlobatarWithItsSeed() async {
        let h = await makeHarness()
        await h.page.setShape(.face(seed: "k9x2", kind: nil))
        #expect(lastMeta(h.gateway)?["shape"] == .string("blobatar:k9x2"))
        #expect(h.page.shape == .face(seed: "k9x2", kind: nil))
    }

    @Test func theShapeShownIsTheStoredOneOrDesktopsDefaultForTheName() async {
        let plain = await makeHarness()
        #expect(plain.page.shape == AvatarShape.defaultShape(for: "scout"))
        let stored = await makeHarness(raw: .object(["shape": .string("blobatar:q1:cloud")]))
        #expect(stored.page.shape == .face(seed: "q1", kind: .cloud))
    }

    @Test func aColorChangeAlsoMarksTheLookCustom() async {
        let h = await makeHarness()
        await h.page.setColor("#E5484D")
        #expect(lastMeta(h.gateway)?["color"] == .string("#E5484D"))
        #expect(lastMeta(h.gateway)?["custom"] == .bool(true))
    }

    @Test func theEmojiIsOneCharacterAndBlankGoesBackToInitials() async {
        let h = await makeHarness()
        await h.page.setEmoji("  🦊🦊  ")
        #expect(lastMeta(h.gateway)?["emoji"] == .string("🦊"))
        #expect(h.page.emoji == "🦊")

        await h.page.setEmoji("   ")
        #expect(lastMeta(h.gateway)?["emoji"] == nil, "the key is removed")
        #expect(h.page.emoji == nil)
    }

    @Test func aRefusedLookChangeToastsAndLeavesTheOldLook() async {
        let h = await makeHarness()
        h.gateway.update { $0.configureResults = [.success(ProfileConfigureResult(ok: true, applied: .init(uiMeta: false)))] }
        await h.page.setShape(.pill)
        #expect(h.page.toast?.text == "Couldn't change the shape. Hermes did not store the change.")
        #expect(h.page.shape == AvatarShape.defaultShape(for: "scout"))
    }

    @Test func theSectionOfTheAgentFollowsItsMetadata() async {
        let store = BotSectionStore()
        _ = store.create(name: "Team", id: "sec-a")
        let h = await makeHarness(raw: .object(["sectionId": .string("sec-a"), "sectionName": .string("Team")]), store: store)
        #expect(h.page.section == BotSection(id: "sec-a", name: "Team"))

        await h.page.setSection(nil)
        #expect(lastMeta(h.gateway)?["sectionId"] == nil)
    }

    @Test func aNewSectionCreatedFromTheAgentPageFilesTheAgent() async {
        let h = await makeHarness()
        await h.page.createSectionAndFile(named: "Clients")
        #expect(h.page.sections.map(\.name) == ["Clients"])
        #expect(lastMeta(h.gateway)?["sectionName"] == .string("Clients"))
    }

    // MARK: New agent

    private func makeNewAgent(
        cloneFrom: String? = nil, now: Date = Date(timeIntervalSince1970: 1_800_000_000)
    ) async -> (NewAgentViewModel, FakeGateway) {
        let gateway = FakeGateway()
        let dashboard = FakeDashboard()
        gateway.update {
            $0.bots = [
                AgentPageViewModelTests.bot(
                    "scout",
                    raw: .object(["color": .string("#0090FF"), "shape": .string("hexagon"), "emoji": .string("🔎")]), revision: 1
                ),
            ]
            $0.configureResults = [.success(ProfileConfigureResult(ok: true, applied: .init(uiMeta: true)))]
        }
        let bots = BotsViewModel(gateway: gateway)
        await bots.loadIfNeeded()
        let model = NewAgentViewModel(
            gateway: gateway, bots: bots, catalog: ModelCatalog(dashboard: dashboard), filter: .ephemeral(), cloneFrom: cloneFrom,
            now: { now }
        )
        return (model, gateway)
    }

    @Test func aNewAgentWritesItsShapeEmojiAndCreationTime() async {
        let (model, gateway) = await makeNewAgent()
        model.handle = "writer"
        model.title = "Writer"
        model.shape = .cloud
        model.emoji = "✍️"
        model.colorHex = "#D6409F"
        gateway.update { $0.bots += [BotProfile(name: "writer")] }
        _ = await model.create()

        let look = gateway.state.withLock { $0.configureRequests.last?.changes.uiMeta?["hermes-bots"] }
        #expect(look?["shape"] == .string("cloud"))
        #expect(look?["emoji"] == .string("✍️"))
        #expect(look?["color"] == .string("#D6409F"))
        #expect(look?["custom"] == .bool(true))
        #expect(look?["created"] == .number(1_800_000_000_000))
        #expect(look?["title"] == .string("Writer"))
    }

    @Test func aNewAgentWithoutLookChoicesStillGetsACreationTimeButIsNotCustom() async {
        let (model, gateway) = await makeNewAgent()
        model.handle = "plain"
        gateway.update { $0.bots += [BotProfile(name: "plain")] }
        _ = await model.create()
        let look = gateway.state.withLock { $0.configureRequests.last?.changes.uiMeta?["hermes-bots"] }
        #expect(look?["created"] != nil)
        #expect(look?["custom"] == nil && look?["shape"] == nil && look?["emoji"] == nil)
    }

    @Test func aDuplicateCopiesTheLookButGetsItsOwnCreationTime() async {
        let (model, gateway) = await makeNewAgent(cloneFrom: "scout")
        #expect(model.colorHex == "#0090FF")
        #expect(model.shape == .hexagon)
        #expect(model.emoji == "🔎")
        gateway.update { $0.bots += [BotProfile(name: model.name)] }
        _ = await model.create()
        let look = gateway.state.withLock { $0.configureRequests.last?.changes.uiMeta?["hermes-bots"] }
        #expect(look?["shape"] == .string("hexagon"))
        #expect(look?["created"] == .number(1_800_000_000_000))
    }
}
