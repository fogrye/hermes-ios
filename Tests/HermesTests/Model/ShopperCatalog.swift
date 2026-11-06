import Foundation
import HermesCore

/// `GET /api/model/options?profile=shopper` of a bot whose providers are OpenRouter and Anthropic: both serve
/// "Sonnet 4.6", as `anthropic/claude-sonnet-4.6` and `claude-sonnet-4-6`. The Anthropic row is the live host's, the
/// OpenRouter row has its ids; the same document is `Packages/HermesCore/Tests/HermesCoreTests/Fixtures/model-options-shopper.json`.
enum ShopperCatalog {
    static let openRouterSonnet = ModelSelection(provider: "openrouter", model: "anthropic/claude-sonnet-4.6")
    static let anthropicSonnet = ModelSelection(provider: "anthropic", model: "claude-sonnet-4-6")

    static let options: ModelOptions = {
        do {
            return try JSONDecoder().decode(ModelOptions.self, from: Data(json.utf8))
        } catch {
            preconditionFailure("The shopper catalog fixture does not decode: \(error)")
        }
    }()

    private static let json = #"""
    {
     "providers": [
      {
       "slug": "openrouter",
       "name": "OpenRouter",
       "is_current": true,
       "is_user_defined": false,
       "models": [
        "anthropic/claude-opus-4.6",
        "anthropic/claude-sonnet-4.6",
        "anthropic/claude-sonnet-4.5",
        "openai/gpt-5.5",
        "google/gemini-2.5-pro"
       ],
       "total_models": 5,
       "source": "hermes",
       "authenticated": true,
       "capabilities": {
        "anthropic/claude-opus-4.6": {"fast": false, "reasoning": true},
        "anthropic/claude-sonnet-4.6": {"fast": false, "reasoning": true},
        "anthropic/claude-sonnet-4.5": {"fast": false, "reasoning": true},
        "openai/gpt-5.5": {"fast": false, "reasoning": true},
        "google/gemini-2.5-pro": {"fast": false, "reasoning": true}
       },
       "featured_models": []
      },
      {
       "slug": "anthropic",
       "name": "Anthropic",
       "is_current": false,
       "is_user_defined": false,
       "models": [
        "claude-fable-5.1",
        "claude-fable-5",
        "claude-opus-5-5",
        "claude-opus-5",
        "claude-sonnet-5",
        "claude-opus-4-8",
        "claude-opus-4-7",
        "claude-opus-4-6",
        "claude-sonnet-4-6",
        "claude-opus-4-5-20251101",
        "claude-sonnet-4-5-20250929",
        "claude-opus-4-20250514",
        "claude-sonnet-4-20250514",
        "claude-haiku-4-5-20251001"
       ],
       "total_models": 14,
       "source": "hermes",
       "authenticated": true,
       "capabilities": {
        "claude-fable-5.1": {"fast": false, "reasoning": true},
        "claude-fable-5": {"fast": false, "reasoning": true},
        "claude-opus-5-5": {"fast": true, "reasoning": true},
        "claude-opus-5": {"fast": true, "reasoning": true},
        "claude-sonnet-5": {"fast": false, "reasoning": true},
        "claude-opus-4-8": {"fast": true, "reasoning": true},
        "claude-opus-4-7": {"fast": false, "reasoning": true},
        "claude-opus-4-6": {"fast": false, "reasoning": true},
        "claude-sonnet-4-6": {"fast": false, "reasoning": true},
        "claude-opus-4-5-20251101": {"fast": false, "reasoning": true},
        "claude-sonnet-4-5-20250929": {"fast": false, "reasoning": true},
        "claude-opus-4-20250514": {"fast": false, "reasoning": true},
        "claude-sonnet-4-20250514": {"fast": false, "reasoning": true},
        "claude-haiku-4-5-20251001": {"fast": false, "reasoning": true}
       },
       "featured_models": []
      }
     ],
     "model": "anthropic/claude-sonnet-4.6",
     "provider": "openrouter"
    }
    """#
}
