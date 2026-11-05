import Foundation
import Testing
@testable import HermesCore

/// Ported from Hermes Desktop `store/model-visibility.test.ts` and `store/custom-models.test.ts`.
@Suite("Model visibility")
struct ModelVisibilityTests {
    private func provider(_ slug: String, _ models: [String], featured: [String] = []) -> ModelProviderOption {
        ModelProviderOption(slug: slug, name: slug, models: models, featuredModels: featured)
    }

    private func key(_ provider: String, _ model: String) -> String { ModelVisibility.key(provider, model) }
    private func sentinel(_ provider: String) -> String { ModelVisibility.sentinelKey(provider) }

    private func effective(_ stored: Set<String>?, _ providers: [ModelProviderOption], known: Set<String>? = nil) -> Set<String> {
        ModelVisibility.effectiveVisibleKeys(stored: stored, providers: providers, known: known)
    }

    // MARK: Resolution

    @Test func newlyConfiguredProvidersStayVisibleWhenStoredChoicesAreStale() {
        let visible = effective([key("copilot", "claude-sonnet.4.6")], [
            provider("copilot", ["claude-sonnet.4.6"]),
            provider("local-ollama", ["qwen3:latest", "llama3.2:latest"]),
        ])
        #expect(visible.contains(key("copilot", "claude-sonnet.4.6")))
        #expect(visible.contains(key("local-ollama", "qwen3:latest")))
        #expect(visible.contains(key("local-ollama", "llama3.2:latest")))
    }

    @Test func modelsTheUserAlreadyJudgedAreNotReAdded() {
        let known: Set = [key("local-ollama", "qwen3:latest"), key("local-ollama", "llama3.2:latest")]
        let visible = effective(
            [key("local-ollama", "qwen3:latest")], [provider("local-ollama", ["qwen3:latest", "llama3.2:latest"])], known: known
        )
        #expect(visible.contains(key("local-ollama", "qwen3:latest")))
        #expect(!visible.contains(key("local-ollama", "llama3.2:latest")))
    }

    @Test func aModelThatAppearedAfterCurationShowsUnlessItsProviderIsHidden() {
        let stored: Set = [key("claude-sub", "sonnet"), sentinel("nous")]
        let known: Set = [key("claude-sub", "sonnet"), key("claude-sub", "haiku"), key("nous", "hermes-4")]
        let providers = [provider("claude-sub", ["sonnet", "haiku", "opus"]), provider("nous", ["hermes-4", "hermes-5"])]
        let visible = effective(stored, providers, known: known)
        #expect(visible.contains(key("claude-sub", "opus")))
        #expect(!visible.contains(key("claude-sub", "haiku")))
        #expect(!visible.contains(key("nous", "hermes-5")))
        // No snapshot yet: nothing counts as new, hide choices stay verbatim.
        #expect(!effective(stored, providers, known: nil).contains(key("claude-sub", "opus")))
    }

    @Test func aHiddenProviderSentinelIsPreservedWithoutReAddingDefaults() {
        let providers = [provider("nous", ["hermes-3-70b", "hermes-3-8b"]), provider("ollama", ["qwen3:latest"])]
        let visible = effective([sentinel("nous")], providers)
        #expect(!visible.contains(key("nous", "hermes-3-70b")))
        #expect(!visible.contains(key("nous", "hermes-3-8b")))
        #expect(!visible.contains(sentinel("nous")))
        #expect(visible.contains(key("ollama", "qwen3:latest")))
    }

    @Test func resolveKeepsSentinelsThatEffectiveStrips() {
        let providers = [provider("nous", ["hermes-x", "hermes-y"]), provider("ollama", ["qwen3:latest"])]
        let resolved = ModelVisibility.resolveVisibleKeys(stored: [sentinel("nous")], providers: providers, known: nil)
        #expect(resolved.contains(sentinel("nous")))
        #expect(!resolved.contains(key("nous", "hermes-x")))
        #expect(resolved.contains(key("ollama", "qwen3:latest")))
        #expect(!effective([sentinel("nous")], providers).contains(sentinel("nous")))
    }

    @Test func nilStoredIsTheDefaultsAndEmptyStoredIsNothing() {
        let providers = [provider("openai", ["gpt-a", "gpt-b"]), provider("nous", ["hermes-x", "hermes-y"])]
        #expect(ModelVisibility.resolveVisibleKeys(stored: nil, providers: providers, known: nil)
            == ModelVisibility.defaultVisibleKeys(providers))
        #expect(ModelVisibility.resolveVisibleKeys(stored: [], providers: providers, known: nil).isEmpty)
    }

    // MARK: Families

    @Test func aDatePinnedSnapshotFoldsIntoItsRollingAlias() {
        #expect(ModelVisibility.collapseFamilies(["claude-opus-4-5", "claude-opus-4-5-20251101"]).map(\.id) == ["claude-opus-4-5"])
    }

    @Test func aDatePinnedSnapshotWithoutAnAliasStandsAlone() {
        let ids = ModelVisibility.collapseFamilies(["claude-opus-4-5-20251101", "claude-haiku-4-5-20251001"]).map(\.id)
        #expect(ids == ["claude-opus-4-5-20251101", "claude-haiku-4-5-20251001"])
    }

    @Test func aFastVariantJoinsItsBase() {
        let families = ModelVisibility.collapseFamilies(["model", "model-fast", "solo-fast"])
        #expect(families == [ModelFamily(id: "model", fastID: "model-fast"), ModelFamily(id: "solo-fast", fastID: nil)])
    }

    @Test func sentinelKeysHaveTheDocumentedFormat() {
        #expect(sentinel("openai") == "openai::")
        #expect(ModelVisibility.isSentinel("openai::"))
        #expect(!ModelVisibility.isSentinel("openai::gpt-4o"))
    }

    // MARK: Toggling

    private let toggleProviders = [
        ModelProviderOption(slug: "openai", models: ["gpt-a", "gpt-b"]),
        ModelProviderOption(slug: "nous", models: ["hermes-x", "hermes-y"]),
    ]

    private func toggle(_ stored: Set<String>?, _ slug: String, _ model: String) -> Set<String> {
        ModelVisibility.toggled(stored: stored, providers: toggleProviders, provider: slug, model: model, known: nil)
    }

    @Test func hidingTheLastModelOfAProviderRecordsItsSentinel() {
        var stored: Set<String>?
        stored = toggle(stored, "openai", "gpt-a")
        stored = toggle(stored, "openai", "gpt-b")
        #expect(stored?.contains(sentinel("openai")) == true)
        let visible = effective(stored, toggleProviders)
        #expect(!visible.contains(key("openai", "gpt-a")) && !visible.contains(key("openai", "gpt-b")))
    }

    @Test func aHiddenProviderStaysHiddenWhenAnotherIsToggled() {
        var stored: Set<String>?
        stored = toggle(stored, "nous", "hermes-x")
        stored = toggle(stored, "nous", "hermes-y")
        stored = toggle(stored, "openai", "gpt-a")
        #expect(stored?.contains(sentinel("nous")) == true)
        let visible = effective(stored, toggleProviders)
        #expect(!visible.contains(key("nous", "hermes-x")) && !visible.contains(key("nous", "hermes-y")))
    }

    @Test func reEnablingClearsOnlyThatProvidersSentinel() {
        let stored = toggle([sentinel("openai"), sentinel("nous")], "openai", "gpt-a")
        #expect(!stored.contains(sentinel("openai")))
        #expect(stored.contains(sentinel("nous")))
        let visible = effective(stored, toggleProviders)
        #expect(visible.contains(key("openai", "gpt-a")))
        #expect(!visible.contains(key("nous", "hermes-x")))
    }

    @Test func reEnablingOneModelOfAHiddenProviderRestoresOnlyThatModel() {
        let visible = effective(toggle([sentinel("openai")], "openai", "gpt-a"), toggleProviders)
        #expect(visible.contains(key("openai", "gpt-a")))
        #expect(!visible.contains(key("openai", "gpt-b")))
    }

    @Test func reHidingTheLastReEnabledModelRestoresTheSentinel() {
        var stored = toggle([sentinel("openai")], "openai", "gpt-a")
        #expect(!stored.contains(sentinel("openai")))
        stored = toggle(stored, "openai", "gpt-a")
        #expect(stored.contains(sentinel("openai")))
        #expect(!effective(stored, toggleProviders).contains(key("openai", "gpt-a")))
    }

    @Test func togglingFromAnEmptyStoredSetAddsOnlyThatModel() {
        let next = toggle([], "openai", "gpt-a")
        #expect(next.contains(key("openai", "gpt-a")))
        #expect(!next.contains(key("openai", "gpt-b")))
        #expect(!next.contains(key("nous", "hermes-x")))
    }

    @Test func togglingOffOneDefaultFromNilKeepsTheOtherDefaults() {
        let next = toggle(nil, "openai", "gpt-a")
        #expect(!next.contains(key("openai", "gpt-a")))
        #expect(next.contains(key("openai", "gpt-b")))
        #expect(next.contains(key("nous", "hermes-x")))
        #expect(!next.contains(sentinel("openai")))
    }

    @Test func aProviderWithoutModelsDoesNotCrash() {
        let providers = [ModelProviderOption(slug: "empty"), ModelProviderOption(slug: "openai", models: ["gpt-a"])]
        let next = ModelVisibility.toggled(
            stored: [key("openai", "gpt-a")], providers: providers, provider: "empty", model: "ghost", known: nil
        )
        #expect(next.contains { $0.hasPrefix("empty::") && !ModelVisibility.isSentinel($0) })
        #expect(next.contains(key("openai", "gpt-a")))
    }

    // MARK: Featured defaults

    @Test func aPublishedFeaturedListIsTheDefault() {
        let nous = provider(
            "nous", ["anthropic/opus", "anthropic/haiku", "google/gemini", "x-ai/grok"],
            featured: ["anthropic/opus", "google/gemini", "x-ai/grok"]
        )
        let visible = ModelVisibility.defaultVisibleKeys([nous])
        #expect(visible.contains(key("nous", "anthropic/opus")))
        #expect(visible.contains(key("nous", "google/gemini")))
        #expect(visible.contains(key("nous", "x-ai/grok")))
        #expect(!visible.contains(key("nous", "anthropic/haiku")))
    }

    @Test func noFeaturedListFallsBackToTheTopN() {
        let visible = ModelVisibility.defaultVisibleKeys([provider("ollama", ["qwen3:latest", "llama3.2:latest"])])
        #expect(visible.contains(key("ollama", "qwen3:latest")) && visible.contains(key("ollama", "llama3.2:latest")))

        let many = (0..<60).map { "m\($0)" }
        let keys = ModelVisibility.defaultVisibleKeys([provider("big", many)])
        #expect(keys.count == ModelVisibility.defaultVisiblePerProvider)
        #expect(keys.contains(key("big", "m0")) && !keys.contains(key("big", "m50")))
    }

    // MARK: Provider switch

    private let switchProviders = [
        ModelProviderOption(slug: "openai", models: ["gpt-a", "gpt-b"]),
        ModelProviderOption(slug: "nous", models: ["hermes-x", "hermes-y"]),
    ]

    private func providerSet(_ stored: Set<String>?, _ slug: String, _ on: Bool, _ providers: [ModelProviderOption]? = nil) -> Set<String> {
        ModelVisibility.providerSet(stored: stored, providers: providers ?? switchProviders, provider: slug, visible: on, known: nil)
    }

    @Test func enablingAProviderShowsEveryModelAndClearsItsSentinel() {
        let next = providerSet([sentinel("openai")], "openai", true)
        let visible = effective(next, switchProviders)
        #expect(visible.contains(key("openai", "gpt-a")) && visible.contains(key("openai", "gpt-b")))
        #expect(!next.contains(sentinel("openai")))
    }

    @Test func disablingAProviderHidesAllAndRecordsTheSentinel() {
        let next = providerSet(nil, "openai", false)
        #expect(next.contains(sentinel("openai")))
        let visible = effective(next, switchProviders)
        #expect(!visible.contains(key("openai", "gpt-a")) && !visible.contains(key("openai", "gpt-b")))
    }

    @Test func theProviderSwitchLeavesOtherProvidersAlone() {
        let next = providerSet([sentinel("nous")], "openai", true)
        #expect(next.contains(sentinel("nous")))
        let visible = effective(next, switchProviders)
        #expect(!visible.contains(key("nous", "hermes-x")))
        #expect(visible.contains(key("openai", "gpt-a")))
    }

    @Test func enablingThenDisablingLeavesACleanHiddenAll() {
        let disabled = providerSet(providerSet(nil, "openai", true), "openai", false)
        #expect(disabled.contains(sentinel("openai")))
        #expect(!disabled.contains { $0.hasPrefix("openai::") && !ModelVisibility.isSentinel($0) })
    }

    @Test func enablingCollapsesFamiliesToOneKey() {
        let next = providerSet(nil, "nous", true, [ModelProviderOption(slug: "nous", models: ["model", "model-fast"])])
        #expect(next.contains(key("nous", "model")))
        #expect(!next.contains(key("nous", "model-fast")))
    }

    // MARK: Known snapshot and reset

    @Test func seedingDoesNotAdoptAStaleAllowlistOverCatalogPresentDefaults() {
        var prefs = ModelPreferences(visible: [key("openai-codex", "gpt-5.5")])
        let providers = [
            provider("openai-codex", ["gpt-5.5", "gpt-6"], featured: ["gpt-5.5", "gpt-6"]),
            provider("qwen", ["qwen3-coder", "qwen4"], featured: ["qwen3-coder"]),
        ]
        prefs.seedKnown(providers)
        let visible = prefs.visibleKeys(providers)
        #expect(visible.contains(key("openai-codex", "gpt-5.5")))
        #expect(visible.contains(key("openai-codex", "gpt-6")))
        #expect(visible.contains(key("qwen", "qwen3-coder")))
        #expect(!visible.contains(key("qwen", "qwen4")), "the explicit hide of a non-default model holds")
    }

    @Test func reSeedingIsInertOnceASnapshotExists() {
        var prefs = ModelPreferences(visible: [key("openai-codex", "gpt-5.5")])
        prefs.seedKnown([provider("openai-codex", ["gpt-5.5"], featured: ["gpt-5.5"])])
        let grown = [provider("openai-codex", ["gpt-5.5", "gpt-7"], featured: ["gpt-5.5", "gpt-7"])]
        prefs.seedKnown(grown)
        #expect(prefs.visibleKeys(grown).contains(key("openai-codex", "gpt-7")))
    }

    @Test func seedingHonoursAHideAllSentinel() {
        var prefs = ModelPreferences(visible: [sentinel("nous")])
        let providers = [provider("nous", ["hermes-4", "hermes-5"], featured: ["hermes-4", "hermes-5"])]
        prefs.seedKnown(providers)
        let visible = prefs.visibleKeys(providers)
        #expect(!visible.contains(key("nous", "hermes-4")) && !visible.contains(key("nous", "hermes-5")))
    }

    @Test func aFreshInstallStaysUnseeded() {
        var prefs = ModelPreferences()
        let providers = [provider("openai-codex", ["gpt-5.5", "gpt-6"], featured: ["gpt-5.5", "gpt-6"])]
        prefs.seedKnown(providers)
        #expect(prefs.known == nil)
        #expect(prefs.visibleKeys(providers) == ModelVisibility.defaultVisibleKeys(providers))
    }

    @Test func resetBringsBackAModelTheSnapshotFrozeHidden() {
        let catalog = [provider("openai-codex", ["gpt-5.5", "gpt-6"]), provider("qwen", ["qwen3-coder"])]
        var prefs = ModelPreferences(
            visible: [key("openai-codex", "gpt-5.5")],
            known: [key("openai-codex", "gpt-5.5"), key("openai-codex", "gpt-6"), key("qwen", "qwen3-coder")]
        )
        let before = prefs.visibleKeys(catalog)
        #expect(!before.contains(key("openai-codex", "gpt-6")))
        #expect(before.contains(key("qwen", "qwen3-coder")))

        prefs.resetVisibility()
        #expect(prefs.visibleKeys(catalog) == ModelVisibility.defaultVisibleKeys(catalog))
        prefs.seedKnown(catalog)
        #expect(prefs.visibleKeys(catalog) == ModelVisibility.defaultVisibleKeys(catalog))
    }

    @Test func resetForgetsWhatTheOldSnapshotCountedAsJudged() {
        let catalog = [provider("openai-codex", ["gpt-5.5", "gpt-6"]), provider("qwen", ["qwen3-coder"])]
        var prefs = ModelPreferences()
        prefs.setVisible([key("openai-codex", "gpt-5.5")], providers: [provider("openai-codex", ["gpt-5.5", "gpt-6-mini"])])
        prefs.resetVisibility()
        prefs.toggleVisibility(provider: "openai-codex", model: "gpt-5.5", in: catalog)

        let returned = [provider("openai-codex", ["gpt-5.5", "gpt-6", "gpt-6-mini"]), catalog[1]]
        let visible = prefs.visibleKeys(returned)
        #expect(visible.contains(key("openai-codex", "gpt-6-mini")))
        #expect(!visible.contains(key("openai-codex", "gpt-5.5")))
    }

    // MARK: Custom models

    @Test func aTypedIdIsOfferedOnlyWhileNoProviderListsIt() {
        let providers = [provider("openrouter", ["openai/gpt-5"])]
        #expect(ModelVisibility.customCandidate(search: "acme/model-x", providers: providers) == "acme/model-x")
        #expect(ModelVisibility.customCandidate(search: "OpenAI/GPT-5", providers: providers) == nil)
        #expect(ModelVisibility.customCandidate(search: "two words", providers: providers) == nil)
        #expect(ModelVisibility.customCandidate(search: "  ", providers: providers) == nil)
    }

    @Test func customIdsAppendUnderTheirOwnProvider() {
        let providers = [provider("openrouter", ["openai/gpt-5"]), provider("nous", ["hermes-4"])]
        let customs = [
            CustomModel(provider: "openrouter", model: "acme/model-x"),
            CustomModel(provider: "nous", model: "hermes-4"),
            CustomModel(provider: "missing", model: "ghost"),
        ]
        let merged = ModelVisibility.withCustomModels(providers, customs: customs)
        #expect(merged.map(\.models) == [["openai/gpt-5", "acme/model-x"], ["hermes-4"]])
        #expect(ModelVisibility.withCustomModels(providers, customs: []) == providers)
    }

    private func openrouter() -> ModelProviderOption {
        provider(
            "openrouter", ["openai/gpt-5", "openai/gpt-6", "anthropic/claude-x"], featured: ["openai/gpt-6", "anthropic/claude-x"]
        )
    }

    @Test func resetKeepsACustomModelStoredAndShown() {
        let qwen = provider("qwen", ["qwen3-coder"])
        var prefs = ModelPreferences()
        prefs.addCustom(provider: "openrouter", model: "acme/model-x", row: openrouter())
        let catalog = prefs.catalog([openrouter(), qwen])
        // A curation saved while the snapshot was live: gpt-6 was listed (a featured default) but left hidden.
        prefs.setVisible([key("openrouter", "acme/model-x")], providers: catalog)
        #expect(!prefs.visibleKeys([openrouter(), qwen]).contains(key("openrouter", "openai/gpt-6")))

        prefs.resetVisibilityKeepingCustoms([openrouter(), qwen])

        let visible = prefs.visibleKeys([openrouter(), qwen])
        #expect(prefs.customs == [CustomModel(provider: "openrouter", model: "acme/model-x")])
        #expect(visible.contains(key("openrouter", "acme/model-x")))
        for defaultKey in ModelVisibility.defaultVisibleKeys(catalog) { #expect(visible.contains(defaultKey)) }
        // A provider with no custom model is not re-curated: it tracks the live defaults.
        #expect(!(prefs.visible ?? []).contains { $0.hasPrefix("qwen::") })
    }

    @Test func resetReturnsToUncustomizedWhenEveryCustomIsAlreadyADefault() {
        let qwen = provider("qwen", ["qwen3-coder"])
        var prefs = ModelPreferences()
        prefs.addCustom(provider: "qwen", model: "qwen-next", row: qwen)
        prefs.resetVisibilityKeepingCustoms([openrouter(), qwen])
        #expect(prefs.visible == nil)
        #expect(prefs.known == nil)
        #expect(prefs.visibleKeys([openrouter(), qwen]).contains(key("qwen", "qwen-next")))
    }

    @Test func removingACustomModelForgetsIt() {
        var prefs = ModelPreferences()
        prefs.addCustom(provider: "qwen", model: "qwen-next")
        #expect(prefs.isCustom(provider: "qwen", model: "qwen-next"))
        prefs.addCustom(provider: "qwen", model: "qwen-next")
        #expect(prefs.customs.count == 1, "adding twice keeps one entry")
        prefs.removeCustom(provider: "qwen", model: "qwen-next")
        #expect(prefs.customs.isEmpty)
    }

    // MARK: Favorites

    @Test func favoritesKeepTheOrderTheyWereStarredIn() {
        var prefs = ModelPreferences()
        prefs.toggleFavorite(provider: "anthropic", model: "claude-opus-5")
        prefs.toggleFavorite(provider: "nous", model: "nous/welcome")
        #expect(prefs.favorites == ["anthropic::claude-opus-5", "nous::nous/welcome"])
        #expect(prefs.isFavorite(provider: "nous", model: "nous/welcome"))
        prefs.toggleFavorite(provider: "anthropic", model: "claude-opus-5")
        #expect(prefs.favorites == ["nous::nous/welcome"])
    }

    @Test func preferencesRoundTripThroughCodable() throws {
        var prefs = ModelPreferences(visible: ["a::b", "c::"], known: ["a::b"], favorites: ["a::b"])
        prefs.addCustom(provider: "a", model: "x")
        let decoded = try JSONDecoder().decode(ModelPreferences.self, from: JSONEncoder().encode(prefs))
        #expect(decoded == prefs)
    }
}
