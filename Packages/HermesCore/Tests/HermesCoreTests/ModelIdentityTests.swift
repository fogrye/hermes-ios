import Foundation
import Testing
@testable import HermesCore

/// The "shopper" bot (a non-default profile) offers Sonnet 4.6 twice: OpenRouter's `anthropic/claude-sonnet-4.6` and
/// Anthropic's `claude-sonnet-4-6`. A model is the pair, never its name.
@Suite("Model identity")
struct ModelIdentityTests {
    private func shopper() throws -> ModelOptions { try Fixture.decode(ModelOptions.self, from: "model-options-shopper") }

    @Test func theShoppersCatalogOffersTheSameNameUnderTwoProviders() throws {
        let options = try shopper()
        #expect(options.provider == "openrouter")
        #expect(options.model == "anthropic/claude-sonnet-4.6")
        #expect(options.providers.map(\.slug) == ["openrouter", "anthropic"])
        let names = options.providers.map { $0.models.map(ModelDisplayName.displayName) }
        #expect(names[0].contains("Sonnet 4.6") && names[1].contains("Sonnet 4.6"))
        #expect(options.providers[0].models.contains("claude-sonnet-4-6") == false)
        #expect(options.providers[1].models.contains("anthropic/claude-sonnet-4.6") == false)
    }

    @Test func aProviderFieldNamesAProviderOnlyWhenItIsSpecific() {
        #expect(ModelIdentity.specificProvider("openrouter") == "openrouter")
        #expect(ModelIdentity.specificProvider(" openrouter ") == "openrouter")
        #expect(ModelIdentity.specificProvider("custom:shop") == "custom:shop")
        for none in [nil, "", "  ", "auto", "AUTO", " Auto "] as [String?] {
            #expect(ModelIdentity.specificProvider(none) == nil, "\(none ?? "nil")")
        }
    }

    @Test func spellingIsTheSameModelButAVendorPrefixIsNot() {
        #expect(ModelIdentity.sameModel("claude-sonnet-4.6", "claude-sonnet-4-6"))
        #expect(ModelIdentity.sameModel("Claude-Sonnet-4-6", "claude-sonnet-4-6"))
        #expect(!ModelIdentity.sameModel("anthropic/claude-sonnet-4.6", "claude-sonnet-4-6"))
        #expect(!ModelIdentity.sameModel("claude-sonnet-4-6", "claude-sonnet-4-5"))
    }

    @Test func aPairResolvesWithinItsOwnProviderOnly() throws {
        let providers = try shopper().providers
        func resolve(_ provider: String?, _ model: String) -> ModelSelection? {
            ModelIdentity.resolve(provider: provider, model: model, in: providers)
        }
        let orSonnet = ModelSelection(provider: "openrouter", model: "anthropic/claude-sonnet-4.6")
        #expect(resolve("openrouter", "anthropic/claude-sonnet-4.6") == orSonnet)
        #expect(resolve("anthropic", "claude-sonnet-4-6") == ModelSelection(provider: "anthropic", model: "claude-sonnet-4-6"))
        // Each provider's own spelling resolves to its own id; the other provider's id is not its model.
        #expect(resolve("anthropic", "anthropic/claude-sonnet-4.6") == ModelSelection(provider: "anthropic", model: "claude-sonnet-4-6"))
        #expect(resolve("openrouter", "claude-sonnet-4-6") == ModelSelection(provider: "openrouter", model: "anthropic/claude-sonnet-4.6"))
        #expect(resolve("openrouter", "claude-opus-5") == nil)
        #expect(resolve("nowhere", "claude-sonnet-4-6") == nil, "a provider the catalog lacks pairs with nothing")
    }

    @Test func aMissingProviderResolvesOnlyWhenOneProviderCanClaimTheModel() throws {
        let providers = try shopper().providers
        for provider in [nil, "", "auto"] as [String?] {
            // Both providers list Sonnet 4.6 (under their own id): an exact id of one is no proof against the other.
            #expect(ModelIdentity.resolve(provider: provider, model: "anthropic/claude-sonnet-4.6", in: providers) == nil)
            #expect(ModelIdentity.resolve(provider: provider, model: "claude-sonnet-4-6", in: providers) == nil)
            #expect(ModelIdentity.resolve(provider: provider, model: "claude-sonnet-4.6", in: providers) == nil)
            // A model one provider lists is that provider's.
            #expect(ModelIdentity.resolve(provider: provider, model: "openai/gpt-5.5", in: providers)?.provider == "openrouter")
            #expect(ModelIdentity.resolve(provider: provider, model: "claude-opus-5", in: providers)?.provider == "anthropic")
        }
    }

    @Test func aProviderIsFoundByItsAliasButASlugWinsOverAnAlias() {
        let user = ModelProviderOption(slug: "shop-or", models: ["m"], aliases: ["custom:shop-or", "openrouter"])
        let builtIn = ModelProviderOption(slug: "openrouter", models: ["m"])
        #expect(ModelIdentity.provider(matching: "custom:shop-or", in: [user, builtIn])?.slug == "shop-or")
        #expect(ModelIdentity.provider(matching: "Custom:Shop-Or", in: [user, builtIn])?.slug == "shop-or")
        #expect(ModelIdentity.provider(matching: "openrouter", in: [user, builtIn])?.slug == "openrouter")
        #expect(ModelIdentity.provider(matching: "auto", in: [user, builtIn]) == nil)
        #expect(ModelIdentity.provider(matching: nil, in: [user, builtIn]) == nil)
    }

    @Test func aliasesDecodeFromTheLiveRowAndDefaultToNone() throws {
        let json = """
        {"providers":[
          {"slug":"openrouter-mock","name":"OpenRouter","models":["m"],"authenticated":true,
           "aliases":["custom:openrouter","custom:openrouter-mock","openrouter","openrouter-mock"]},
          {"slug":"anthropic","models":["m"],"authenticated":true}
        ]}
        """
        let options = try JSONDecoder().decode(ModelOptions.self, from: Data(json.utf8))
        #expect(options.providers[0].aliases == ["custom:openrouter", "custom:openrouter-mock", "openrouter", "openrouter-mock"])
        #expect(options.providers[1].aliases.isEmpty)
    }
}
