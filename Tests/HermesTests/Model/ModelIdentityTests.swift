import Foundation
import HermesCore
import Testing
@testable import Hermes

/// A model is the pair (provider slug, model id), never the display name or a normalised id: the "shopper" bot's
/// OpenRouter `anthropic/claude-sonnet-4.6` and Anthropic `claude-sonnet-4-6` both read "Sonnet 4.6" and must never
/// stand in for one another (checkmark, capabilities, what a session.info or a remembered snapshot says).
@MainActor
struct ModelIdentityTests {
    private let openRouter = ShopperCatalog.openRouterSonnet
    private let anthropic = ShopperCatalog.anthropicSonnet

    private func checked(_ current: CurrentModel, preferences: ModelPreferences = ModelPreferences()) -> [ModelSelection] {
        ModelPickerContent.sections(options: ShopperCatalog.options, current: current, query: "", preferences: preferences)
            .flatMap(\.rows).filter(\.isCurrent).map(\.selection)
    }

    private struct Rig {
        let controls: ModelControls
        let gateway: FakeGateway
        let filter: ModelFilterStore
    }

    private func makeRig(
        model: ModelSelection? = nil, options: ModelOptions = ShopperCatalog.options, runtime: String? = "rt1"
    ) async -> Rig {
        let gateway = FakeGateway()
        let dashboard = FakeDashboard()
        dashboard.update { $0.modelOptionsResult = .success(options) }
        let catalog = ModelCatalog(dashboard: dashboard)
        await catalog.load(profile: "shopper")
        let filter = ModelFilterStore.ephemeral()
        let controls = ModelControls(catalog: catalog, filter: filter, profile: "shopper", gateway: gateway)
        controls.resolveRuntime = { runtime }
        if let model { controls.adopt(model: model.model, provider: model.provider, reasoningEffort: nil, fast: nil) }
        return Rig(controls: controls, gateway: gateway, filter: filter)
    }

    // MARK: Picker checkmark

    @Test func eachProvidersSonnetIsCheckedOnlyUnderItsOwnProvider() {
        #expect(checked(CurrentModel(provider: "openrouter", model: "anthropic/claude-sonnet-4.6")) == [openRouter])
        #expect(checked(CurrentModel(provider: "anthropic", model: "claude-sonnet-4-6")) == [anthropic])
    }

    @Test func aModelWhoseProviderIsMissingOrAutoIsNeverGuessedBetweenTwoProviders() {
        // Both providers list Sonnet 4.6, each under its own id: with no provider, neither id proves which one serves it.
        for provider in [nil, "", "auto"] as [String?] {
            #expect(checked(CurrentModel(provider: provider, model: "anthropic/claude-sonnet-4.6")).isEmpty, "provider \(provider ?? "nil")")
            #expect(checked(CurrentModel(provider: provider, model: "claude-sonnet-4-6")).isEmpty, "provider \(provider ?? "nil")")
            #expect(checked(CurrentModel(provider: provider, model: "openai/gpt-5.5")).count == 1, "a model only one provider lists")
        }
    }

    // MARK: Capabilities

    @Test func capabilitiesAreNeverBorrowedFromAnotherProvider() {
        let options = ModelOptions(providers: [
            ModelProviderOption(slug: "a", models: ["shared"], capabilities: ["shared": ModelCapabilities(fast: true, reasoning: true)]),
            ModelProviderOption(slug: "b", models: ["shared"], capabilities: ["shared": ModelCapabilities(reasoning: false)]),
        ])
        #expect(ModelPickerContent.capabilities(in: options, provider: "b", model: "shared")?.fast == false)
        #expect(ModelPickerContent.capabilities(in: options, provider: nil, model: "shared") == nil, "two providers list it")
        #expect(ModelPickerContent.capabilities(in: options, provider: "auto", model: "shared") == nil)
        #expect(ModelPickerContent.capabilities(in: options, provider: "gone", model: "shared") == nil, "a provider the catalog lacks")
    }

    // MARK: What the server reports

    @Test func aSessionInfoWithoutAProviderNeverErasesTheKnownOne() async {
        let rig = await makeRig(model: openRouter)
        for provider in [nil, "", "auto"] as [String?] {
            rig.controls.adopt(model: openRouter.model, provider: provider, reasoningEffort: nil, fast: nil)
            #expect(rig.controls.provider == "openrouter", "provider \(provider ?? "nil")")
            #expect(rig.controls.model == openRouter.model)
        }
        rig.controls.adopt(model: nil, provider: "auto", reasoningEffort: "low", fast: nil)
        #expect(rig.controls.provider == "openrouter")
    }

    @Test func aSessionInfoSpellingTheSameModelDifferentlyKeepsItsProviderButAnotherModelDoesNot() async {
        let rig = await makeRig(model: anthropic)
        rig.controls.adopt(model: "claude-sonnet-4.6", provider: nil, reasoningEffort: nil, fast: nil)
        #expect(rig.controls.provider == "anthropic", "dots for dashes is the same model")
        // The same name with a vendor prefix is OpenRouter's id, not Anthropic's: nothing proves the provider any more.
        rig.controls.adopt(model: "anthropic/claude-sonnet-4.6", provider: nil, reasoningEffort: nil, fast: nil)
        #expect(rig.controls.provider == nil)
    }

    @Test func aSessionInfoNamingAProviderReplacesTheKnownOne() async {
        let rig = await makeRig(model: anthropic)
        rig.controls.adopt(model: openRouter.model, provider: "openrouter", reasoningEffort: nil, fast: nil)
        #expect(rig.controls.current == CurrentModel(provider: "openrouter", model: "anthropic/claude-sonnet-4.6"))
    }

    @Test func aRememberedProviderOfAutoIsNoProvider() async {
        let rig = await makeRig()
        rig.controls.seed(ModelControls.Remembered(model: "claude-sonnet-4-6", provider: "auto", reasoning: nil, fast: false))
        #expect(rig.controls.provider == nil)
        #expect(rig.controls.remembered.provider == nil)
    }

    // MARK: Picks

    @Test func aPickNamesTheProviderOnTheWireAndASilentInfoDoesNotUndoIt() async {
        let rig = await makeRig(model: anthropic)
        await rig.controls.pick(openRouter)
        #expect(rig.gateway.calls.contains("setModel(rt1,openrouter,anthropic/claude-sonnet-4.6,false)"))
        rig.controls.adopt(model: openRouter.model, provider: "auto", reasoningEffort: nil, fast: nil)
        #expect(rig.controls.current == CurrentModel(provider: "openrouter", model: "anthropic/claude-sonnet-4.6"))

        // And back: the other Sonnet, picked and reported, leaves the OpenRouter one unchecked.
        await rig.controls.pick(anthropic)
        #expect(rig.gateway.calls.contains("setModel(rt1,anthropic,claude-sonnet-4-6,false)"))
        rig.controls.adopt(model: anthropic.model, provider: nil, reasoningEffort: nil, fast: nil)
        #expect(checked(rig.controls.current) == [anthropic])
    }

    // MARK: Chats

    @Test func aBotChatStartsOnItsBotsOwnProviderAndModel() {
        let bot = BotProfile(name: "shopper", model: "anthropic/claude-sonnet-4.6", provider: "openrouter")
        let harness = ChatHarness(target: .bot(bot))
        let controls = harness.model.modelControls
        #expect(controls.profile == "shopper")
        #expect(controls.current == CurrentModel(provider: "openrouter", model: "anthropic/claude-sonnet-4.6"))
    }

    @Test func aBotWhoseProviderIsAutoHasNoProviderYet() {
        let bot = BotProfile(name: "shopper", model: "anthropic/claude-sonnet-4.6", provider: "auto")
        let harness = ChatHarness(target: .bot(bot))
        #expect(harness.model.modelControls.provider == nil)
    }

    @Test func aChatKeepsItsOwnPairWhenTheServerSaysNothingAboutTheProvider() async {
        let harness = ChatHarness(
            target: .session(Fixture.summary(profile: "shopper")), history: Fixture.history(),
            configure: { dashboard, gateway in
                dashboard.update { $0.modelOptionsResult = .success(ShopperCatalog.options) }
                gateway.update { $0.resumeModel = "anthropic/claude-sonnet-4.6"; $0.resumeProvider = "openrouter" }
            }
        )
        await harness.start()
        let controls = harness.model.modelControls
        #expect(controls.current == CurrentModel(provider: "openrouter", model: "anthropic/claude-sonnet-4.6"))

        harness.emit(.sessionInfo(model: "anthropic/claude-sonnet-4.6", provider: "auto", running: nil), runtimeID: "rt-s1")
        harness.emit(.sessionInfo(model: "anthropic/claude-sonnet-4.6", provider: nil, running: nil), runtimeID: "rt-s1")
        // Events apply in order: once the last one's level shows, the two before it have been applied.
        harness.emit(
            .sessionInfo(model: "anthropic/claude-sonnet-4.6", provider: "", running: nil, reasoningEffort: "high"), runtimeID: "rt-s1"
        )
        #expect(await eventually { controls.reasoning == .high })
        #expect(controls.current == CurrentModel(provider: "openrouter", model: "anthropic/claude-sonnet-4.6"))
    }

    @Test func snapshotsRestoreTheExactPairPerSession() {
        let defaults = UserDefaults(suiteName: "ModelIdentityTests-\(UUID().uuidString)")!
        let store = ModelSnapshotStore(server: "https://a.example", defaults: defaults)
        store.save(
            ModelControls.Remembered(model: openRouter.model, provider: openRouter.provider, reasoning: "low", fast: false),
            for: SessionKey(id: "s1", profile: "shopper")
        )
        store.save(
            ModelControls.Remembered(model: anthropic.model, provider: anthropic.provider, reasoning: "low", fast: false),
            for: SessionKey(id: "s2", profile: "shopper")
        )
        let first = ChatHarness(target: .session(Fixture.summary(id: "s1", profile: "shopper")), modelSnapshots: store)
        let second = ChatHarness(target: .session(Fixture.summary(id: "s2", profile: "shopper")), modelSnapshots: store)
        #expect(first.model.modelControls.current == CurrentModel(provider: "openrouter", model: "anthropic/claude-sonnet-4.6"))
        #expect(second.model.modelControls.current == CurrentModel(provider: "anthropic", model: "claude-sonnet-4-6"))
    }
}

extension ModelIdentityTests {
    @Test func theCatalogOfAChatIsItsOwnProfilesNotTheDefaultAgents() async {
        let bot = BotProfile(name: "shopper", model: "anthropic/claude-sonnet-4.6", provider: "openrouter")
        let harness = ChatHarness(target: .bot(bot))
        let controls = harness.model.modelControls
        await controls.catalog.load(profile: controls.profile)
        #expect(harness.dashboard.state.withLock { $0.modelOptionsProfiles } == ["shopper"])

        let plain = ChatHarness(target: .newChat(profile: nil))
        await plain.model.modelControls.catalog.load(profile: plain.model.modelControls.profile)
        #expect(plain.dashboard.state.withLock { $0.modelOptionsProfiles } == [nil])
    }
}

// MARK: Display and favourites

extension ModelIdentityTests {
    @Test func rowsOfTwoProvidersSharingATitleNameTheirProviderAndOthersDoNot() {
        let rows = ModelPickerContent.sections(options: ShopperCatalog.options, current: CurrentModel(), query: "").flatMap(\.rows)
        let sonnets = rows.filter { $0.title == "Sonnet 4.6" }
        #expect(sonnets.map(\.selection) == [openRouter, anthropic])
        #expect(sonnets.map(\.displayTitle) == ["Sonnet 4.6 · OpenRouter", "Sonnet 4.6 · Anthropic"])
        let gpt = rows.first { $0.model == "openai/gpt-5.5" }
        #expect(gpt?.qualifier == nil)
        #expect(gpt?.displayTitle == "GPT-5.5")
    }

    @Test func theProviderIsNamedOnlyWhileTheOtherModelIsListed() async {
        let rig = await makeRig(model: openRouter)
        #expect(rig.controls.pillLabel == "Sonnet 4.6 · OpenRouter")
        rig.filter.toggleVisibility(provider: "anthropic", model: "claude-sonnet-4-6", in: ShopperCatalog.options)
        #expect(rig.controls.pillLabel == "Sonnet 4.6", "Anthropic's Sonnet is hidden: the name is unique")
        rig.filter.toggleFavorite(provider: "anthropic", model: "claude-sonnet-4-6")
        #expect(rig.controls.pillLabel == "Sonnet 4.6 · OpenRouter", "a starred model is listed even when hidden")
    }

    @Test func thePillTitleAndAccessibilityFollowThePairBothWays() async {
        let rig = await makeRig(model: openRouter)
        #expect(rig.controls.title == "Sonnet 4.6 · OpenRouter")
        await rig.controls.pick(anthropic)
        #expect(rig.controls.pillLabel == "Sonnet 4.6 · Anthropic")
        #expect(rig.controls.title == "Sonnet 4.6 · Anthropic")
        await rig.controls.pick(openRouter)
        #expect(rig.controls.pillLabel == "Sonnet 4.6 · OpenRouter")
    }

    @Test func everySharedNameIsQualifiedNotJustSonnet() async {
        let rig = await makeRig(model: ModelSelection(provider: "anthropic", model: "claude-opus-4-6"))
        #expect(rig.controls.pillLabel == "Opus 4.6 · Anthropic")
    }

    @Test func aModelWhoseProviderIsUnknownIsNotGivenAProvider() async {
        let rig = await makeRig()
        rig.controls.adopt(model: "claude-sonnet-4.6", provider: nil, reasoningEffort: nil, fast: nil)
        #expect(rig.controls.pillLabel == "Sonnet 4.6", "both providers could serve it")
    }

    @Test func theHeaderSubtitleOfABotChatNamesTheBotsProvider() async {
        let bot = BotProfile(name: "shopper", model: "anthropic/claude-sonnet-4.6", provider: "openrouter")
        let harness = ChatHarness(target: .bot(bot), configure: { dashboard, _ in
            dashboard.update { $0.modelOptionsResult = .success(ShopperCatalog.options) }
        })
        let controls = harness.model.modelControls
        #expect(harness.model.modelSubtitle == "Sonnet 4.6", "the catalog has not loaded yet")
        await controls.catalog.load(profile: controls.profile)
        #expect(harness.model.modelSubtitle == "Sonnet 4.6 · OpenRouter")
    }

    @Test func aNewChatOfABotStartsWithItsProviderToo() {
        let harness = ChatHarness(
            target: .newChat(profile: "shopper"), fallbackModel: "anthropic/claude-sonnet-4.6", fallbackProvider: "openrouter"
        )
        #expect(harness.model.modelControls.current == CurrentModel(provider: "openrouter", model: "anthropic/claude-sonnet-4.6"))
    }

    @Test func aProviderTheSessionNamesByAnAliasIsTheCatalogsRow() {
        let options = ModelOptions(providers: [
            ModelProviderOption(slug: "shop-or", name: "OpenRouter", models: ["anthropic/claude-sonnet-4.6"], aliases: ["custom:shop-or"]),
            ModelProviderOption(slug: "anthropic", name: "Anthropic", models: ["claude-sonnet-4-6"]),
        ])
        let rows = ModelPickerContent.sections(
            options: options, current: CurrentModel(provider: "custom:shop-or", model: "anthropic/claude-sonnet-4.6"), query: ""
        ).flatMap(\.rows)
        #expect(rows.filter(\.isCurrent).map(\.selection) == [ModelSelection(provider: "shop-or", model: "anthropic/claude-sonnet-4.6")])
    }

    @Test func favouritesAndVisibilityKeyOnThePairNotTheName() {
        var preferences = ModelPreferences()
        preferences.toggleFavorite(provider: "openrouter", model: "anthropic/claude-sonnet-4.6")
        let rows = ModelPickerContent
            .sections(options: ShopperCatalog.options, current: CurrentModel(), query: "", preferences: preferences)
            .flatMap(\.rows).filter { $0.title == "Sonnet 4.6" }
        #expect(rows.filter(\.isFavorite).map(\.selection) == [openRouter])
        #expect(preferences.favorites == ["openrouter::anthropic/claude-sonnet-4.6"])
        #expect(!preferences.isFavorite(provider: "anthropic", model: "claude-sonnet-4-6"))
    }
}
