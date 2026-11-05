import HermesCore
import Testing
@testable import Hermes

struct ModelPickerContentTests {
    private let options = FakeDashboard.sampleModelOptions

    @Test func onlyAuthenticatedProvidersBecomeSections() {
        let sections = ModelPickerContent.sections(options: options, current: CurrentModel(), query: "")
        #expect(sections.map(\.slug) == ["nous", "anthropic"])
        #expect(sections[1].title == "Anthropic")
        #expect(sections[1].rows.map(\.model) == ["claude-opus-5", "claude-sonnet-4-6"])
        #expect(sections[1].rows[0].title == "Opus 5")
        #expect(sections[1].rows[0].capabilities == ModelCapabilities(fast: true, reasoning: true))
        #expect(sections[0].rows[0].selection == ModelSelection(provider: "nous", model: "nous/welcome"))
    }

    @Test func searchMatchesIdProviderAndDisplayName() {
        func slugs(_ query: String) -> [String] {
            ModelPickerContent.sections(options: options, current: CurrentModel(), query: query).flatMap(\.rows).map(\.model)
        }
        #expect(slugs("sonnet") == ["claude-sonnet-4-6"])
        #expect(slugs("Opus 5") == ["claude-opus-5"])            // display name, tokens in any order
        #expect(slugs("anthropic") == ["claude-opus-5", "claude-sonnet-4-6"])   // provider name selects its models
        #expect(slugs("nous welcome") == ["nous/welcome"])
        #expect(slugs("nothing like this").isEmpty)
        #expect(slugs("  ") == ["nous/welcome", "claude-opus-5", "claude-sonnet-4-6"])
    }

    @Test func currentModelIsCheckedAndItsProviderLeads() {
        let sections = ModelPickerContent.sections(
            options: options, current: CurrentModel(provider: "anthropic", model: "claude-sonnet-4-6"), query: ""
        )
        #expect(sections.map(\.slug) == ["anthropic", "nous"])
        #expect(sections.flatMap(\.rows).filter(\.isCurrent).map(\.model) == ["claude-sonnet-4-6"])
    }

    @Test func aProviderTheCatalogDoesNotKnowIsIgnoredWhenMarking() {
        // The profile default reports provider "auto" and an OpenRouter-style id with dots.
        let sections = ModelPickerContent.sections(
            options: options, current: CurrentModel(provider: "auto", model: "anthropic/claude-sonnet-4.6"), query: ""
        )
        #expect(sections.flatMap(\.rows).filter(\.isCurrent).map(\.model) == ["claude-sonnet-4-6"])
    }

    @Test func aKnownProviderMustMatchToo() {
        let twice = ModelOptions(providers: [
            ModelProviderOption(slug: "a", models: ["shared"]),
            ModelProviderOption(slug: "b", models: ["shared"]),
        ])
        let b = ModelPickerContent.sections(options: twice, current: CurrentModel(provider: "b", model: "shared"), query: "")
        #expect(b.map(\.slug) == ["b", "a"])
        #expect(b[0].rows[0].isCurrent && !b[1].rows[0].isCurrent)
        // Provider unknown: the first listing wins, never two checkmarks.
        let unknown = ModelPickerContent.sections(options: twice, current: CurrentModel(provider: nil, model: "shared"), query: "")
        #expect(unknown.flatMap(\.rows).filter(\.isCurrent).count == 1)
    }

    @Test func capabilitiesComeFromTheNamedProviderOrAnywhere() {
        #expect(ModelPickerContent.capabilities(in: options, provider: "anthropic", model: "claude-opus-5")?.fast == true)
        #expect(ModelPickerContent.capabilities(in: options, provider: nil, model: "claude-opus-5")?.fast == true)
        #expect(ModelPickerContent.capabilities(in: options, provider: "anthropic", model: "claude-opus-4.6") == nil)
        // The session reports its own spelling: prefix and dots resolve to the catalog's id.
        #expect(ModelPickerContent.capabilities(in: options, provider: "anthropic", model: "anthropic/claude-opus-5") != nil)
        #expect(ModelPickerContent.capabilities(in: options, provider: "nous", model: "nous/welcome")?.canDisableReasoning == true)
        #expect(ModelPickerContent.capabilities(in: options, provider: "unknown-slug", model: "claude-opus-5")?.fast == true)
    }

    @Test func matchingToleratesPrefixCaseAndDots() {
        #expect(ModelPickerContent.matches("anthropic/claude-opus-4.6", "claude-opus-4-6"))
        #expect(ModelPickerContent.matches("Claude-Opus-5", "claude-opus-5"))
        #expect(!ModelPickerContent.matches("claude-opus-5", "claude-opus-4-5"))
    }
}
