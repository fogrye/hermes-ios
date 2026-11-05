import Foundation
import HermesCore
import Testing
@testable import Hermes

/// The New Agent sheet: handle rules, the create → photo → look flow, duplicates and the failures the user must see.
@MainActor
struct NewAgentViewModelTests {
    struct Harness {
        let model: NewAgentViewModel
        let gateway: FakeGateway
        let bots: BotsViewModel
    }

    private func makeHarness(cloneFrom: String? = nil, listing: [BotProfile]? = nil) async -> Harness {
        let gateway = FakeGateway()
        let rows = [
            AgentPageViewModelTests.bot("default", isDefault: true),
            AgentPageViewModelTests.bot("scout", raw: .object(["title": .string("Scout"), "color": .string("#0090FF")]), revision: 1),
        ]
        gateway.update { $0.bots = rows }
        let bots = BotsViewModel(gateway: gateway)
        await bots.loadIfNeeded()
        // What the roster answers once the agent exists.
        gateway.update { $0.bots = listing ?? rows + [AgentPageViewModelTests.bot("writer", raw: .object([:]), revision: 0)] }
        let dashboard = FakeDashboard()
        let model = NewAgentViewModel(
            gateway: gateway, bots: bots, catalog: ModelCatalog(dashboard: dashboard), filter: .ephemeral(), cloneFrom: cloneFrom
        )
        return Harness(model: model, gateway: gateway, bots: bots)
    }

    @Test func handleRulesAreCheckedAsTheUserTypes() async {
        let h = await makeHarness()
        #expect(!h.model.canCreate, "nothing typed yet")
        #expect(h.model.handleMessage == nil, "no complaint before the first character")

        h.model.handle = "Root"
        #expect(h.model.problem == .reserved)
        #expect(h.model.handleMessage?.contains("reserved") == true)
        h.model.handle = "scout"
        #expect(h.model.problem == .taken)
        #expect(h.model.handleMessage?.contains("already exists") == true)
        h.model.handle = "my agent!"
        #expect(h.model.problem == .invalidCharacters)
        h.model.handle = "Research Helper"
        #expect(h.model.name == "research-helper")
        #expect(h.model.canCreate)
    }

    @Test func theHandleFollowsTheTitleUntilItIsEditedByHand() async {
        let h = await makeHarness()
        h.model.title = "Research Helper"
        h.model.titleChanged()
        #expect(h.model.handle == "research-helper")
        h.model.handle = "rh"
        h.model.handleChanged()
        h.model.title = "Something else"
        h.model.titleChanged()
        #expect(h.model.handle == "rh")
    }

    @Test func createStoresThePhotoThenWritesTheLookAndReturnsTheAgent() async throws {
        let h = await makeHarness()
        h.model.handle = "writer"
        h.model.title = "Writer"
        h.model.details = "Drafts text"
        h.model.colorHex = "#E5484D"
        h.model.photo = Data([1, 2, 3])
        h.model.cloneFrom = "scout"
        h.model.model = ModelSelection(provider: "anthropic", model: "claude-sonnet-4-6")
        h.model.instructions = "  Be brief.  "
        h.model.withoutBundledSkills = true
        h.model.copyAPIKeys = false
        h.gateway.update {
            $0.createResults = [.success(ProfileCreation(name: "writer", soulWritten: true, modelSet: true))]
            $0.configureResults = [.success(ProfileConfigureResult(ok: true, applied: .init(uiMeta: true)))]
        }

        let agent = await h.model.create()
        #expect(agent?.name == "writer")
        let request = try #require(h.gateway.state.withLock { $0.createRequests }.first)
        #expect(request == NewProfile(
            name: "writer", description: "Drafts text", cloneFrom: "scout", noSkills: true, soul: "Be brief.",
            model: ModelSelection(provider: "anthropic", model: "claude-sonnet-4-6"), mirrorCredentials: false
        ))
        let calls = h.gateway.calls.filter { $0 != "listBots" }
        #expect(calls == ["create-profile(writer)", "avatar(writer)", "configure(writer)"])
        let configure = try #require(h.gateway.state.withLock { $0.configureRequests }.first)
        let look = try #require(configure.changes.uiMeta?["hermes-bots"]?.objectValue)
        #expect(look["title"] == .string("Writer"))
        #expect(look["color"] == .string("#E5484D"))
        #expect(look["imageKind"] == .string("photo"))
        #expect(h.model.notice == nil)
        #expect(h.model.errorMessage == nil)
    }

    @Test func aTakenHandleIsReportedInTheServersTermsAndNothingElseRuns() async {
        let h = await makeHarness()
        h.model.handle = "writer"
        h.model.photo = Data([1])
        h.gateway.update {
            $0.createResults = [.failure(GatewayError.rpc(code: 4062, message: "Profile 'writer' already exists."))]
        }
        #expect(await h.model.create() == nil)
        #expect(h.model.errorMessage == "An agent called “writer” already exists.")
        #expect(!h.gateway.calls.contains("avatar(writer)"))
        #expect(!h.gateway.calls.contains("configure(writer)"))
        #expect(!h.model.isCreating)
    }

    @Test func aReservedHandleRefusedByTheServerIsReported() async {
        let h = await makeHarness()
        h.model.handle = "writer"
        h.gateway.update { $0.createResults = [.failure(GatewayError.rpc(code: 4062, message: "Profile name 'writer' is reserved."))] }
        #expect(await h.model.create() == nil)
        #expect(h.model.errorMessage == "“writer” is reserved. Pick another handle.")
    }

    @Test func aModelThatDidNotStickKeepsTheAgentAndSaysSo() async {
        let h = await makeHarness()
        h.model.handle = "writer"
        h.model.model = ModelSelection(provider: "anthropic", model: "claude-sonnet-4-6")
        h.gateway.update { $0.createResults = [.success(ProfileCreation(name: "writer", modelSet: false))] }
        let agent = await h.model.create()
        #expect(agent?.name == "writer")
        #expect(h.model.notice?.contains("its model") == true)
    }

    @Test func aFailedPhotoKeepsTheAgentAndSaysSo() async {
        let h = await makeHarness()
        h.model.handle = "writer"
        h.model.photo = Data([1])
        h.gateway.update { $0.avatarError = GatewayError.rpc(code: 5000, message: "too big") }
        let agent = await h.model.create()
        #expect(agent != nil)
        #expect(h.model.notice?.contains("its photo") == true)
    }

    @Test func aCreatedAgentTheRosterDoesNotListYetIsReported() async {
        let h = await makeHarness(listing: [AgentPageViewModelTests.bot("default", isDefault: true)])
        h.model.handle = "writer"
        #expect(await h.model.create() == nil)
        #expect(h.model.errorMessage?.contains("did not show up") == true)
    }

    @Test func duplicatingPrefillsFromTheSourceAndPicksAFreeHandle() async throws {
        let h = await makeHarness(cloneFrom: "scout")
        #expect(h.model.cloneFrom == "scout")
        #expect(h.model.handle == "scout-2")
        #expect(h.model.title == "Scout Copy")
        #expect(h.model.colorHex == "#0090FF")
        #expect(h.model.canCreate)
        h.model.handle = "writer"
        _ = await h.model.create()
        let request = try #require(h.gateway.state.withLock { $0.createRequests }.first)
        #expect(request.cloneFrom == "scout")
    }
}
