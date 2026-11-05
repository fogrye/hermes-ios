import Foundation
import Testing
@testable import HermesCore

@Suite("Model options")
struct ModelOptionsTests {
    @Test func liveOptionsDocumentDecodes() throws {
        let options = try Fixture.decode(ModelOptions.self, from: "model-options")
        #expect(options.model == "anthropic/claude-opus-4.6")
        #expect(options.provider == "auto")
        #expect(options.providers.map(\.slug) == ["nous", "anthropic"])

        let nous = options.providers[0]
        #expect(nous.name == "Nous · free tier")
        #expect(nous.models == ["nous/welcome"])
        #expect(nous.authenticated)
        #expect(!nous.isCurrent)
        #expect(nous.capabilities(of: "nous/welcome") == ModelCapabilities(fast: false, reasoning: true, canDisableReasoning: true))

        let anthropic = options.providers[1]
        #expect(anthropic.models.count == 14)
        #expect(anthropic.totalModels == 14)
        #expect(anthropic.capabilities(of: "claude-opus-5-5") == ModelCapabilities(fast: true, reasoning: true))
        #expect(anthropic.capabilities(of: "claude-sonnet-5").canDisableReasoning == nil)
        // A model the catalog says nothing about can do nothing special.
        #expect(anthropic.capabilities(of: "unknown") == ModelCapabilities())
        #expect(options.capabilities(provider: "anthropic", model: "claude-opus-5") == ModelCapabilities(fast: true, reasoning: true))
        #expect(options.capabilities(provider: "nope", model: "claude-opus-5") == nil)
    }

    @Test func onlyAuthenticatedProvidersAreOffered() throws {
        let json = """
        {"providers":[
          {"slug":"a","name":"A","models":["m"],"authenticated":true},
          {"slug":"b","name":"B","models":["m"],"authenticated":false},
          {"slug":"c","models":["m"]}
        ]}
        """
        let options = try JSONDecoder().decode(ModelOptions.self, from: Data(json.utf8))
        #expect(options.authenticatedProviders.map(\.slug) == ["a"])
        // Missing optional fields fall back: name → slug, total → count, no capabilities.
        let third = options.providers[2]
        #expect(third.name == "c")
        #expect(third.totalModels == 1)
        #expect(!third.authenticated)
        #expect(options.model == nil)
    }

    @Test func reasoningLevelsParseServerSpellings() {
        #expect(ReasoningEffort(serverValue: "High") == .high)
        #expect(ReasoningEffort(serverValue: " xhigh ") == .xhigh)
        #expect(ReasoningEffort(serverValue: "false") == ReasoningEffort.none)
        #expect(ReasoningEffort(serverValue: "disabled") == ReasoningEffort.none)
        #expect(ReasoningEffort(serverValue: "") == nil)
        #expect(ReasoningEffort(serverValue: "bogus") == nil)
        #expect(ReasoningEffort(serverValue: nil) == nil)
        #expect(ReasoningEffort.xhigh.shortLabel == "XHigh")
        #expect(!ReasoningEffort.selectable.contains(.none))
    }
}
