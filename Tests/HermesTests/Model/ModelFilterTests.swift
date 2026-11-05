import Foundation
import HermesCore
import Testing
@testable import Hermes

/// The picker's Favorites / visibility / custom-model behaviour and the on-device store behind it.
@MainActor
struct ModelFilterTests {
    private let options = ModelOptions(providers: [
        ModelProviderOption(
            slug: "nous", name: "Nous", models: ["nous/welcome"],
            capabilities: ["nous/welcome": ModelCapabilities(reasoning: true)]
        ),
        ModelProviderOption(
            slug: "anthropic", name: "Anthropic",
            models: ["claude-opus-5", "claude-sonnet-4-6", "claude-haiku-4-5", "claude-haiku-4-5-20251001"],
            featuredModels: ["claude-opus-5", "claude-sonnet-4-6"]
        ),
        ModelProviderOption(slug: "openrouter", name: "OpenRouter", models: ["x/y"], authenticated: false),
    ])

    private func models(_ sections: [ModelPickerSection]) -> [String: [String]] {
        Dictionary(uniqueKeysWithValues: sections.map { ($0.slug, $0.rows.map(\.model)) })
    }

    private func store() -> ModelFilterStore { ModelFilterStore.ephemeral() }

    // MARK: Picker content

    @Test func theCuratedDefaultShowsTheFeaturedShortlistOnly() {
        let sections = ModelPickerContent.sections(options: options, current: CurrentModel(), query: "")
        #expect(models(sections) == ["nous": ["nous/welcome"], "anthropic": ["claude-opus-5", "claude-sonnet-4-6"]])
    }

    @Test func theCurrentModelStaysShownWhileHidden() {
        let current = CurrentModel(provider: "anthropic", model: "claude-haiku-4-5-20251001")
        let sections = ModelPickerContent.sections(options: options, current: current, query: "")
        let anthropic = sections.first { $0.slug == "anthropic" }?.rows ?? []
        #expect(anthropic.map(\.model).contains("claude-haiku-4-5-20251001"))
        #expect(anthropic.first { $0.isCurrent }?.model == "claude-haiku-4-5-20251001")
    }

    @Test func favoritesLeadInStarOrderAndAppearOnce() {
        var prefs = ModelPreferences()
        prefs.toggleFavorite(provider: "nous", model: "nous/welcome")
        prefs.toggleFavorite(provider: "anthropic", model: "claude-haiku-4-5")   // hidden by the featured default
        let sections = ModelPickerContent.sections(options: options, current: CurrentModel(), query: "", preferences: prefs)

        #expect(sections.map(\.slug) == ["favorites", "anthropic"])
        #expect(sections[0].title == "Favorites")
        #expect(sections[0].rows.map(\.model) == ["nous/welcome", "claude-haiku-4-5"])
        #expect(sections[0].rows.allSatisfy { $0.isFavorite })
        #expect(sections[1].rows.map(\.model) == ["claude-opus-5", "claude-sonnet-4-6"])
    }

    @Test func hidingModelsRemovesThemFromThePickerAndAProviderSwitchHidesItsSection() {
        let anthropic = options.authenticatedProviders
        var prefs = ModelPreferences()
        prefs.toggleVisibility(provider: "anthropic", model: "claude-opus-5", in: anthropic)
        #expect(models(ModelPickerContent.sections(options: options, current: CurrentModel(), query: "", preferences: prefs))["anthropic"]
            == ["claude-sonnet-4-6"])

        prefs.setProviderVisible(false, provider: "nous", in: anthropic)
        let sections = ModelPickerContent.sections(options: options, current: CurrentModel(), query: "", preferences: prefs)
        #expect(sections.map(\.slug) == ["anthropic"])
    }

    @Test func aFastSiblingFollowsItsBaseAndASnapshotFoldsAway() {
        let catalog = ModelOptions(providers: [ModelProviderOption(
            slug: "p", models: ["m", "m-fast", "claude-x", "claude-x-20251101"]
        )])
        let rows = ModelPickerContent.sections(options: catalog, current: CurrentModel(), query: "").flatMap(\.rows).map(\.model)
        #expect(rows == ["m", "m-fast", "claude-x"])
        let manage = ModelPickerContent.manageSections(options: catalog, preferences: ModelPreferences(), query: "")
        #expect(manage.flatMap(\.rows).map(\.model) == ["m", "claude-x"], "one row per family")
    }

    @Test func searchFindsOnlyShownModelsButTheManageListSearchesEverything() {
        let picker = ModelPickerContent.sections(options: options, current: CurrentModel(), query: "haiku")
        #expect(picker.isEmpty)
        let manage = ModelPickerContent.manageSections(options: options, preferences: ModelPreferences(), query: "haiku")
        #expect(manage.map(\.slug) == ["anthropic"])
        #expect(manage[0].rows.map(\.model) == ["claude-haiku-4-5"])
        #expect(manage[0].rows[0].isVisible == false)
        #expect(ModelPickerContent.manageSections(options: options, preferences: ModelPreferences(), query: "Nous").map(\.slug) == ["nous"])
        #expect(ModelPickerContent.manageSections(options: options, preferences: ModelPreferences(), query: "Opus 5")[0].rows.map(\.model)
            == ["claude-opus-5"])
    }

    @Test func manageSectionsReportSwitchStateAndOnlyAuthenticatedProviders() {
        let manage = ModelPickerContent.manageSections(options: options, preferences: ModelPreferences(), query: "")
        #expect(manage.map(\.slug) == ["nous", "anthropic"])
        #expect(manage[1].isOn)
        #expect(manage[1].rows.map(\.isVisible) == [true, true, false])
    }

    @Test func aCustomModelAppearsInBothListsAndIsRemovable() {
        var prefs = ModelPreferences()
        prefs.addCustom(provider: "anthropic", model: "claude-next", row: options.providers[1])
        let sections = ModelPickerContent.sections(options: options, current: CurrentModel(), query: "", preferences: prefs)
        #expect(models(sections)["anthropic"]?.contains("claude-next") == true)
        #expect(models(sections)["anthropic"]?.contains("claude-opus-5") == true, "the provider keeps its shortlist")
        let manage = ModelPickerContent.manageSections(options: options, preferences: prefs, query: "next")
        #expect(manage[0].rows[0].isCustom)
        prefs.removeCustom(provider: "anthropic", model: "claude-next")
        #expect(ModelPickerContent.manageSections(options: options, preferences: prefs, query: "next").isEmpty)
    }

    // MARK: Store

    @Test func preferencesPersistPerServerAndSurviveARestart() {
        let suite = "ModelFilterTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = ModelFilterStore(server: "https://a.example", defaults: defaults)
        first.toggleFavorite(provider: "nous", model: "nous/welcome")
        first.toggleVisibility(provider: "anthropic", model: "claude-opus-5", in: options)
        first.addCustom(provider: "anthropic", model: "claude-next", in: options)

        let again = ModelFilterStore(server: "https://a.example", defaults: defaults)
        #expect(again.preferences == first.preferences)
        #expect(again.preferences.favorites == ["nous::nous/welcome"])
        #expect(!again.preferences.visibleKeys(options.authenticatedProviders).contains("anthropic::claude-opus-5"))

        let other = ModelFilterStore(server: "https://b.example", defaults: defaults)
        #expect(other.preferences == ModelPreferences(), "another gateway starts from the defaults")
    }

    @Test func resetRestoresTheDefaultsAndKeepsFavoritesAndCustoms() {
        let filter = store()
        filter.toggleFavorite(provider: "nous", model: "nous/welcome")
        filter.addCustom(provider: "anthropic", model: "claude-next", in: options)
        filter.toggleVisibility(provider: "anthropic", model: "claude-opus-5", in: options)
        filter.setProviderVisible(false, provider: "nous", in: options)

        filter.resetVisibility(in: options)

        let visible = filter.preferences.visibleKeys(options.authenticatedProviders)
        #expect(visible.contains("anthropic::claude-opus-5") && visible.contains("nous::nous/welcome"))
        #expect(visible.contains("anthropic::claude-next"))
        #expect(filter.preferences.favorites == ["nous::nous/welcome"])
        #expect(filter.preferences.customs == [CustomModel(provider: "anthropic", model: "claude-next")])
    }

    @Test func aNewlyAppearingModelShowsAfterCurationUnlessItsProviderWasHidden() {
        let filter = store()
        filter.toggleVisibility(provider: "anthropic", model: "claude-opus-5", in: options)   // curated: opus hidden
        let grown = ModelOptions(providers: [
            options.providers[0],
            ModelProviderOption(
                slug: "anthropic", name: "Anthropic", models: options.providers[1].models + ["claude-opus-6"],
                featuredModels: ["claude-opus-5", "claude-sonnet-4-6", "claude-opus-6"]
            ),
        ])
        let visible = filter.preferences.visibleKeys(grown.authenticatedProviders)
        #expect(visible.contains("anthropic::claude-opus-6"))
        #expect(!visible.contains("anthropic::claude-opus-5"), "the user's hide holds")
    }
}
