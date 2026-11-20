import Foundation
import HermesCore
import Testing
@testable import Hermes

/// The agent page: what it loads, how model / reasoning / skills / tools / look / description are written and what happens
/// when the server refuses or reports a conflict.
@MainActor
struct AgentPageViewModelTests {
    struct Harness {
        let page: AgentPageViewModel
        let gateway: FakeGateway
        let dashboard: FakeDashboard
        let bots: BotsViewModel
    }

    static func bot(
        _ name: String, isDefault: Bool = false, description: String? = nil, raw: JSONValue? = nil, revision: Int? = nil
    ) -> BotProfile {
        let meta = raw.flatMap { value in
            (try? JSONEncoder().encode(value)).flatMap { try? JSONDecoder().decode(BotMeta.self, from: $0) }
        }
        return BotProfile(
            name: name, description: description, isDefault: isDefault, meta: meta, rawMeta: raw, metaRevision: revision
        )
    }

    private func makeHarness(
        name: String = "scout", bots: [BotProfile]? = nil, description: ProfileDescription? = nil
    ) async -> Harness {
        let gateway = FakeGateway()
        let dashboard = FakeDashboard()
        let rows = bots ?? (name == "default"
            ? [Self.bot("default", isDefault: true)]
            : [Self.bot("default", isDefault: true), Self.bot(name, raw: .object(["title": .string("Scout")]), revision: 2)])
        gateway.update {
            $0.bots = rows
            $0.descriptions[name] = description ?? ProfileDescription(
                name: name, description: "Finds things", soul: "# Scout\nYou research.",
                skills: [ProfileSkillState(name: "alpha", enabled: true), ProfileSkillState(name: "beta", enabled: false)],
                toolsets: [
                    ProfileToolset(name: "web", label: "Web", enabled: true),
                    ProfileToolset(name: "file", label: "Files", enabled: false),
                ]
            )
            $0.profileReasoning[name] = .high
        }
        dashboard.update {
            $0.skillsResult = .success([
                SkillInfo(name: "alpha", description: "A", category: "apple", enabled: true),
                SkillInfo(name: "beta", description: "B", category: "apple", enabled: false),
                SkillInfo(name: "gamma", description: "C", category: "web", enabled: true),
            ])
        }
        let botsModel = BotsViewModel(gateway: gateway)
        await botsModel.loadIfNeeded()
        let page = AgentPageViewModel(
            name: name, gateway: gateway, dashboard: dashboard, bots: botsModel,
            catalog: ModelCatalog(dashboard: dashboard), filter: .ephemeral()
        )
        return Harness(page: page, gateway: gateway, dashboard: dashboard, bots: botsModel)
    }

    // MARK: Loading

    @Test func loadFillsEveryFactOnce() async {
        let h = await makeHarness()
        #expect(h.page.details == nil && !h.page.hasLoaded)
        await h.page.load()

        #expect(h.page.hasLoaded)
        #expect(h.page.title == "Scout")
        #expect(h.page.handle == "@scout")
        #expect(h.page.agentDescription == "Finds things")
        #expect(h.page.instructionsPreview == "Scout")
        #expect(h.page.reasoning == .high)
        #expect(h.page.modelTitle == "Opus 4.6")
        #expect(h.page.enabledSkillCount == 2)
        #expect(h.page.disabledSkills == ["beta"])
        #expect(h.page.enabledToolsetCount == 1)
        // REST calls of a non-default agent are scoped to it, the catalog too.
        #expect(h.dashboard.calls.contains("skills(scout)"))
        #expect(h.dashboard.calls.contains("modelOptions"))
    }

    @Test func theDefaultAgentIsTheUnscopedProfile() async {
        let h = await makeHarness(name: "default")
        await h.page.load()
        #expect(h.dashboard.calls.contains("skills(nil)"))
        #expect(h.page.isDefault)
        #expect(h.page.title == "Hermes")
    }

    @Test func anAnswerThatFailsLeavesTheOthersAndThePreviousValues() async {
        let h = await makeHarness()
        await h.page.load()
        h.gateway.update { $0.describeError = GatewayError.timeout(method: "profiles.describe") }
        h.dashboard.update { $0.skillsResult = .success([SkillInfo(name: "only")]) }
        await h.page.load()
        #expect(h.page.details?.soul == "# Scout\nYou research.", "the failed answer keeps the last known copy")
        #expect(h.page.skills?.map(\.name) == ["only"])
    }

    @Test func revalidateSkipsFreshDataAndRefetchesStaleData() async {
        var clock = Date(timeIntervalSince1970: 1_000)
        let h = await makeHarness()
        let page = AgentPageViewModel(
            name: "scout", gateway: h.gateway, dashboard: h.dashboard, bots: h.bots,
            catalog: ModelCatalog(dashboard: h.dashboard), filter: .ephemeral(), now: { clock }, staleAfter: 30
        )
        await page.load()
        await page.revalidate()
        #expect(h.gateway.calls.filter { $0 == "describe(scout)" }.count == 1)
        clock = clock.addingTimeInterval(31)
        await page.revalidate()
        #expect(h.gateway.calls.filter { $0 == "describe(scout)" }.count == 2)
    }

    // MARK: Model and reasoning

    private let sonnet = ModelSelection(provider: "anthropic", model: "claude-sonnet-4-6")

    @Test func pickingAModelWritesItThroughConfigureAndRefreshesTheFacts() async {
        let h = await makeHarness()
        await h.page.load()
        var changed = 0
        h.page.onModelChanged = { changed += 1 }
        h.gateway.update { $0.configureResults = [.success(ProfileConfigureResult(ok: true, applied: .init(model: true)))] }
        h.dashboard.update {
            $0.modelInfoResult = .success(ModelInfo(model: "claude-sonnet-4-6", provider: "anthropic", effectiveContextLength: 200_000))
        }

        await h.page.pickModel(sonnet)

        let request = h.gateway.state.withLock { $0.configureRequests.last }
        #expect(request?.name == "scout")
        #expect(request?.changes.model == sonnet)
        #expect(request?.changes.confirmExpensiveModel == false)
        #expect(h.page.modelTitle == "Sonnet 4.6")
        #expect(h.page.contextLength == "\(200_000.formatted()) tokens")
        #expect(h.page.modelError == nil)
        #expect(changed == 1)
    }

    @Test func aGuardedModelAsksFirstAndTheResendCarriesTheFlag() async {
        let h = await makeHarness()
        await h.page.load()
        h.gateway.update {
            $0.configureResults = [
                .success(ProfileConfigureResult(ok: true, applied: .init(), confirmMessage: "Billed per token.")),
                .success(ProfileConfigureResult(ok: true, applied: .init(model: true))),
            ]
        }
        await h.page.pickModel(sonnet)
        #expect(h.page.modelConfirmation?.message == "Billed per token.")
        #expect(h.page.modelTitle == "Opus 4.6", "nothing changed before the user agrees")

        guard let asked = h.page.modelConfirmation else { return }
        h.page.modelConfirmation = nil  // what SwiftUI does as the alert button is tapped
        await h.page.confirmModel(asked)
        #expect(h.page.modelConfirmation == nil)
        let flags = h.gateway.state.withLock { $0.configureRequests.map(\.changes.confirmExpensiveModel) }
        #expect(flags == [false, true])
    }

    @Test func aSecondConfirmationRequestIsAFailureNotALoop() async {
        let h = await makeHarness()
        h.gateway.update {
            $0.configureResults = [.success(ProfileConfigureResult(ok: true, applied: .init(), confirmMessage: "Costs more."))]
        }
        await h.page.pickModel(sonnet)
        guard let asked = h.page.modelConfirmation else { return }
        h.page.modelConfirmation = nil
        await h.page.confirmModel(asked)
        #expect(h.page.modelConfirmation == nil)
        #expect(h.page.modelError?.contains("asked for confirmation again") == true)
        #expect(h.gateway.state.withLock { $0.configureRequests.count } == 2)
    }

    @Test func aModelTheServerDidNotWriteIsReportedAndKeepsTheOldOne() async {
        let h = await makeHarness()
        await h.page.load()
        h.gateway.update { $0.configureResults = [.success(ProfileConfigureResult(ok: false, applied: .init(model: false)))] }
        await h.page.pickModel(sonnet)
        #expect(h.page.modelError == "Hermes did not change the model.")
        #expect(h.page.modelTitle == "Opus 4.6")
    }

    @Test func aFailedModelChangeSaysWhy() async {
        let h = await makeHarness()
        h.gateway.update { $0.configureResults = [.failure(GatewayError.rpc(code: 5001, message: "Unknown provider"))] }
        await h.page.pickModel(sonnet)
        #expect(h.page.modelError == "Couldn't change the model. Unknown provider")
    }

    @Test func reasoningChangesAtOnceAndRollsBackWhenRefused() async {
        let h = await makeHarness()
        await h.page.load()
        await h.page.setReasoning(.low)
        #expect(h.page.reasoning == .low)
        #expect(h.gateway.calls.contains("set-reasoning(scout,low)"))

        h.gateway.update { $0.reasoningError = GatewayError.rpc(code: 4002, message: "unknown reasoning value") }
        await h.page.setReasoning(.max)
        #expect(h.page.reasoning == .low)
        #expect(h.page.toast?.text == "Couldn't change the reasoning level. unknown reasoning value")
    }

    // MARK: Skills and tools

    @Test func switchingASkillOffSendsEveryDisabledSkill() async {
        let h = await makeHarness()
        await h.page.load()
        h.gateway.update { $0.configureResults = [.success(ProfileConfigureResult(ok: true, applied: .init(skills: true)))] }
        let gamma = SkillInfo(name: "gamma", category: "web")

        await h.page.setSkill(gamma, enabled: false)

        let request = h.gateway.state.withLock { $0.configureRequests.last }
        #expect(request?.changes.disabledSkills == ["beta", "gamma"])
        #expect(h.page.disabledSkills == ["beta", "gamma"])
        #expect(h.page.enabledSkillCount == 1)
    }

    @Test func switchingASkillOnRemovesItFromTheDisabledSet() async {
        let h = await makeHarness()
        await h.page.load()
        h.gateway.update { $0.configureResults = [.success(ProfileConfigureResult(ok: true, applied: .init(skills: true)))] }
        await h.page.setSkill(SkillInfo(name: "beta", category: "apple"), enabled: true)
        #expect(h.gateway.state.withLock { $0.configureRequests.last?.changes.disabledSkills?.isEmpty } == true)
        #expect(h.page.disabledSkills.isEmpty)
    }

    @Test func aRefusedSkillChangeIsUndoneWithAMessage() async {
        let h = await makeHarness()
        await h.page.load()
        // `applied.skills == false`: the server answered but the write did not land.
        h.gateway.update { $0.configureResults = [.success(ProfileConfigureResult(ok: false, applied: .init(skills: false)))] }
        await h.page.setSkill(SkillInfo(name: "gamma", category: "web"), enabled: false)
        #expect(h.page.disabledSkills == ["beta"])
        #expect(h.page.toast?.text == "Couldn't disable gamma. Hermes did not store the change.")
    }

    @Test func aMissingAppliedFlagCountsAsRefused() async {
        let h = await makeHarness()
        await h.page.load()
        h.gateway.update { $0.configureResults = [.success(ProfileConfigureResult(ok: true, applied: .init()))] }
        await h.page.setSkill(SkillInfo(name: "gamma", category: "web"), enabled: false)
        #expect(h.page.disabledSkills == ["beta"])
    }

    @Test func toolsetsSendTheWholeEnabledSelection() async {
        let h = await makeHarness()
        await h.page.load()
        h.gateway.update { $0.configureResults = [.success(ProfileConfigureResult(ok: true, applied: .init(toolsets: true)))] }
        let files = ProfileToolset(name: "file", label: "Files", enabled: false)
        await h.page.setToolset(files, enabled: true)
        #expect(h.gateway.state.withLock { $0.configureRequests.last?.changes.enabledToolsets } == ["web", "file"])
        #expect(h.page.enabledToolsetCount == 2)

        h.gateway.update { $0.configureResults = [.failure(GatewayError.timeout(method: "profiles.configure"))] }
        await h.page.setToolset(ProfileToolset(name: "web", label: "Web", enabled: true), enabled: false)
        #expect(h.page.toolsets?.first { $0.name == "web" }?.enabled == true, "rolled back")
        #expect(h.page.toast?.style == .error)
    }

    // MARK: Look (ui_meta)

    @Test func theLookIsMergedIntoWhatTheServerHoldsAndSentWithItsRevision() async {
        let raw: JSONValue = .object([
            "title": .string("Scout"), "shape": .string("hexagon"), "chat": .string("local-only"), "image": .string("data:x"),
        ])
        let h = await makeHarness(bots: [Self.bot("default", isDefault: true), Self.bot("scout", raw: raw, revision: 7)])
        h.gateway.update { $0.configureResults = [.success(ProfileConfigureResult(ok: true, applied: .init(uiMeta: true)))] }

        await h.page.setPinned(true)

        let request = h.gateway.state.withLock { $0.configureRequests.last }
        #expect(request?.changes.uiMetaExpectedRevisions == ["hermes-bots": 7])
        #expect(request?.changes.uiMeta?["hermes-bots"] == .object([
            "title": .string("Scout"), "shape": .string("hexagon"), "pinned": .bool(true),
        ]))
        #expect(h.page.toast == nil)
    }

    @Test func aRevisionConflictRereadsAndRetries() async {
        let h = await makeHarness()
        let first = Self.bot("scout", raw: .object(["title": .string("Scout")]), revision: 1)
        let second = Self.bot("scout", raw: .object(["title": .string("Renamed elsewhere"), "pinned": .bool(false)]), revision: 2)
        h.gateway.update {
            $0.botsQueue = [[first], [second]]
            $0.configureResults = [
                .success(ProfileConfigureResult(ok: false, applied: .init(uiMeta: false, uiMetaConflicts: ["hermes-bots": 2]))),
                .success(ProfileConfigureResult(ok: true, applied: .init(uiMeta: true))),
            ]
        }
        await h.page.setHidden(true)

        let requests = h.gateway.state.withLock { $0.configureRequests }
        #expect(requests.map(\.changes.uiMetaExpectedRevisions) == [["hermes-bots": 1], ["hermes-bots": 2]])
        // The retry merges into the NEWER document: the other writer's title survives.
        #expect(requests.last?.changes.uiMeta?["hermes-bots"]?["title"] == .string("Renamed elsewhere"))
        #expect(requests.last?.changes.uiMeta?["hermes-bots"]?["hidden"] == .bool(true))
        #expect(h.page.toast == nil)
    }

    @Test func conflictsThatNeverEndAreReported() async {
        let h = await makeHarness()
        h.gateway.update {
            $0.configureResults = [
                .success(ProfileConfigureResult(ok: false, applied: .init(uiMeta: false, uiMetaConflicts: ["hermes-bots": 9]))),
            ]
        }
        await h.page.setColor("#E5484D")
        #expect(h.gateway.state.withLock { $0.configureRequests.count } == 3)
        #expect(h.page.toast?.text.contains("changed elsewhere") == true)
        // The optimistic color is replaced by what the server holds.
        #expect(h.page.colorHex == nil)
    }

    @Test func uiMetaFailuresAreSwallowedByTheServerSoTheAppliedFlagIsChecked() async {
        let h = await makeHarness()
        // `ok: true` but `applied.ui_meta == false` is how the server reports a swallowed error.
        h.gateway.update { $0.configureResults = [.success(ProfileConfigureResult(ok: true, applied: .init(uiMeta: false)))] }
        await h.page.setPinned(true)
        #expect(h.page.toast?.text == "Couldn't pin the agent. Hermes did not store the change.")
        #expect(h.page.isPinned == false)
    }

    @Test func theNewLookShowsAtOnceBeforeTheServerAnswers() async {
        let h = await makeHarness()
        let gate = AsyncGate()
        h.gateway.update {
            $0.configureGate = gate
            $0.configureResults = [.success(ProfileConfigureResult(ok: true, applied: .init(uiMeta: true)))]
        }
        let task = Task { await h.page.setColor("#30A46C") }
        #expect(await eventually { h.page.colorHex == "#30A46C" })
        gate.open()
        await task.value
    }

    @Test func renamingWritesTheTitleAndAnEmptyTitleRemovesIt() async {
        let h = await makeHarness()
        h.gateway.update { $0.configureResults = [.success(ProfileConfigureResult(ok: true, applied: .init(uiMeta: true)))] }
        await h.page.commitTitle("  Scout Prime ")
        #expect(h.gateway.state.withLock { $0.configureRequests.last?.changes.uiMeta?["hermes-bots"]?["title"] } == .string("Scout Prime"))

        await h.page.commitTitle("")
        #expect(h.gateway.state.withLock { $0.configureRequests.last?.changes.uiMeta?["hermes-bots"]?["title"] } == nil)
    }

    @Test func aPhotoIsStoredAsAnAssetAndMarkedInTheLook() async {
        let h = await makeHarness()
        h.gateway.update { $0.configureResults = [.success(ProfileConfigureResult(ok: true, applied: .init(uiMeta: true)))] }
        await h.page.setPhoto(Data([0xFF, 0xD8, 0xFF]), mimeType: "image/jpeg")
        #expect(h.gateway.state.withLock { $0.avatarRequests.map { "\($0.name):\($0.bytes ?? -1)" } } == ["scout:3"])
        #expect(h.gateway.state.withLock { $0.configureRequests.last?.changes.uiMeta?["hermes-bots"]?["imageKind"] } == .string("photo"))

        await h.page.removePhoto()
        #expect(h.gateway.state.withLock { $0.avatarRequests.last?.bytes } == nil)
        #expect(h.gateway.state.withLock { $0.configureRequests.last?.changes.uiMeta?["hermes-bots"]?["imageKind"] } == .string("shape"))
    }

    @Test func aRefusedPhotoChangesNothing() async {
        let h = await makeHarness()
        h.gateway.update { $0.avatarError = GatewayError.rpc(code: 4069, message: "asset too large") }
        await h.page.setPhoto(Data([1]), mimeType: "image/jpeg")
        #expect(h.page.toast?.text == "Couldn't set the photo. asset too large")
        #expect(h.gateway.state.withLock { $0.configureRequests.isEmpty })
    }

    // MARK: Description

    @Test func theDescriptionIsWrittenThroughConfigure() async {
        let h = await makeHarness(bots: [Self.bot("default", isDefault: true), Self.bot("scout", description: "Finds things", revision: 0)])
        h.gateway.update { $0.configureResults = [.success(ProfileConfigureResult(ok: true, applied: .init(description: true)))] }
        await h.page.commitDescription("  Finds and reads things ")
        #expect(h.gateway.state.withLock { $0.configureRequests.last?.changes.description } == "Finds and reads things")
        #expect(h.page.toast == nil)
    }

    @Test func anUnchangedDescriptionSendsNothing() async {
        let h = await makeHarness(bots: [Self.bot("default", isDefault: true), Self.bot("scout", description: "Same", revision: 0)])
        await h.page.commitDescription("Same ")
        #expect(h.gateway.state.withLock { $0.configureRequests.isEmpty })
    }

    @Test func aRefusedDescriptionShowsAMessageAndTheServersText() async {
        let h = await makeHarness(bots: [Self.bot("default", isDefault: true), Self.bot("scout", description: "Old", revision: 0)])
        h.gateway.update { $0.configureResults = [.success(ProfileConfigureResult(ok: false, applied: .init(description: false)))] }
        await h.page.commitDescription("New")
        #expect(h.page.toast?.text == "Couldn't save the description. Hermes did not store the change.")
        #expect(h.page.agentDescription == "Old")
    }

    // MARK: Delete

    @Test func deletingRemovesTheAgentAndTellsTheSession() async {
        let h = await makeHarness()
        var deleted: [String] = []
        h.page.onDeleted = { deleted.append($0) }
        h.page.requestDelete()
        #expect(h.page.isConfirmingDelete)

        await h.page.confirmDelete()

        #expect(h.dashboard.calls.contains("deleteProfile(scout)"))
        #expect(h.page.isDeleted)
        #expect(!h.page.isConfirmingDelete)
        #expect(deleted == ["scout"])
    }

    @Test func aDeletionThatIsStillSettlingCountsAsDeleted() async {
        let h = await makeHarness()
        h.dashboard.update { $0.deleteProfileResult = .success(ProfileDeletion(settlementPending: true)) }
        await h.page.confirmDelete()
        #expect(h.page.isDeleted)
        #expect(h.page.deleteError == nil)
    }

    @Test func aFailedDeletionKeepsTheAgentAndSaysWhy() async {
        let h = await makeHarness()
        h.dashboard.update { $0.deleteProfileResult = .failure(DashboardError.http(status: 409, detail: "Profile is in use")) }
        await h.page.confirmDelete()
        #expect(!h.page.isDeleted)
        #expect(h.page.deleteError == "Couldn't delete Scout. Profile is in use")
    }

    @Test func theDefaultAgentCannotBeDeleted() async {
        let h = await makeHarness(name: "default")
        h.page.requestDelete()
        #expect(!h.page.isConfirmingDelete)
        await h.page.confirmDelete()
        #expect(!h.dashboard.calls.contains("deleteProfile(default)"))
    }

    // MARK: Instructions

    @Test func theEditorSavesWhenTheServerTextIsUnchanged() async {
        let h = await makeHarness()
        await h.page.load()
        h.dashboard.update { $0.soulResult = .success("# Scout\nYou research.") }
        h.gateway.update { $0.configureResults = [.success(ProfileConfigureResult(ok: true, applied: .init(soul: true)))] }
        let editor = h.page.makeInstructionsEditor()
        #expect(editor.text == "# Scout\nYou research." && !editor.hasChanges)

        editor.text = "# Scout\nYou research carefully."
        #expect(editor.hasChanges)
        #expect(await editor.save())
        #expect(h.gateway.state.withLock { $0.configureRequests.last?.changes.soul } == "# Scout\nYou research carefully.")
        #expect(h.page.details?.soul == "# Scout\nYou research carefully.")
        #expect(!editor.hasChanges)
    }

    @Test func aTextChangedElsewhereIsOfferedInsteadOfOverwritten() async {
        let h = await makeHarness()
        await h.page.load()
        let editor = h.page.makeInstructionsEditor()
        editor.text = "mine"
        h.dashboard.update { $0.soulResult = .success("theirs") }

        #expect(await editor.save() == false)
        #expect(editor.conflict == "theirs")
        #expect(h.gateway.state.withLock { $0.configureRequests.isEmpty }, "nothing was written")

        h.gateway.update { $0.configureResults = [.success(ProfileConfigureResult(ok: true, applied: .init(soul: true)))] }
        #expect(await editor.overwrite())
        #expect(editor.conflict == nil)
        #expect(h.gateway.state.withLock { $0.configureRequests.last?.changes.soul } == "mine")
    }

    @Test func useTheirsDropsTheEdit() async {
        let h = await makeHarness()
        await h.page.load()
        let editor = h.page.makeInstructionsEditor()
        editor.text = "mine"
        h.dashboard.update { $0.soulResult = .success("theirs") }
        _ = await editor.save()
        editor.adoptServerText()
        #expect(editor.text == "theirs" && !editor.hasChanges && editor.conflict == nil)
    }

    @Test func openingTheEditorPicksUpTheFreshTextUnlessTheUserAlreadyTyped() async {
        let h = await makeHarness()
        await h.page.load()
        h.dashboard.update { $0.soulResult = .success("fresh") }

        let untouched = h.page.makeInstructionsEditor()
        await untouched.refresh()
        #expect(untouched.text == "fresh" && !untouched.hasChanges)

        let typing = h.page.makeInstructionsEditor()
        typing.text = "typed"
        await typing.refresh()
        #expect(typing.text == "typed", "the user's edit stays")
        #expect(typing.baseline == "fresh")
    }

    @Test func anInstructionsWriteThatDidNotLandIsAnError() async {
        let h = await makeHarness()
        await h.page.load()
        h.dashboard.update { $0.soulResult = .success("# Scout\nYou research.") }
        h.gateway.update { $0.configureResults = [.success(ProfileConfigureResult(ok: false, applied: .init(soul: false)))] }
        let editor = h.page.makeInstructionsEditor()
        editor.text = "x"
        #expect(await editor.save() == false)
        #expect(editor.error == "Couldn't save the instructions. Hermes did not store the change.")
        #expect(editor.hasChanges)
    }

    // MARK: Grouping

    @Test func skillsAreGroupedByCategoryAndSearchable() {
        let skills = [
            SkillInfo(name: "git", description: "Version control", category: "software-development"),
            SkillInfo(name: "pdf", description: "Read PDFs", category: ""),
            SkillInfo(name: "notes", description: "Apple Notes", category: "apple"),
            SkillInfo(name: "debug", description: "Fix bugs", category: "software-development"),
        ]
        let groups = SkillGrouping.groups(skills)
        #expect(groups.map(\.title) == ["Apple", "Software Development", "Other"])
        #expect(groups[1].skills.map(\.name) == ["debug", "git"])
        #expect(SkillGrouping.groups(skills, query: "pdf").map(\.title) == ["Other"])
        #expect(SkillGrouping.groups(skills, query: "VERSION").flatMap(\.skills).map(\.name) == ["git"])
        #expect(SkillGrouping.groups(skills, query: "zzz").isEmpty)
    }
}
