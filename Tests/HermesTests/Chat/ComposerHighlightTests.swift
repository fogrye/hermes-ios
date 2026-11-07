import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

private func entry(
    _ command: String, kind: SlashSuggestion.Kind = .command, mode: SlashArgumentMode? = nil, disposition: String? = nil
) -> CommandCatalog.Entry {
    CommandCatalog.Entry(
        command: command, description: "desc of \(command)", category: kind == .skill ? nil : "Session", kind: kind,
        argumentMode: mode, desktopDisposition: disposition
    )
}

private let catalog = CommandCatalog(
    entries: [
        entry("/new", mode: .text), entry("/retry"), entry("/undo", mode: .text), entry("/clear", disposition: "terminal"),
        entry("/reload-mcp"), entry("/work-log", kind: .skill),
    ],
    canon: ["/reset": "/new", "/new": "/new", "/clear": "/clear"]
)

@Suite("Composer highlights")
struct ComposerHighlightTests {
    @MainActor
    private func model(roster: [BotProfile] = [], active: String? = nil) async -> ComposerSuggestionsModel {
        let gateway = FakeGateway()
        gateway.chat.update { $0.catalog = catalog }
        let model = ComposerSuggestionsModel(
            service: gateway, scope: { .init(runtimeID: "rt1", profile: active) }, agents: { roster }, sleep: { _ in }, debounce: .zero
        )
        model.draftChanged("/")
        _ = await eventually { model.catalogRevision > 0 }
        return model
    }

    private func texts(_ highlights: [ComposerHighlight], in draft: String) -> [String] {
        highlights.map { String(draft[$0.range]) }
    }

    @Test("the command token follows the sending rules: a leading word without a slash inside")
    func commandSpan() {
        func span(_ draft: String) -> String? { ComposerHighlights.commandSpan(in: draft).map { String(draft[$0]) } }
        #expect(span("/new") == "/new")
        #expect(span("/undo 2") == "/undo")
        #expect(span("/undo\nmore") == "/undo")
        #expect(span("/") == nil, "a bare slash is prose")
        #expect(span("/usr/local") == nil, "a path is prose")
        #expect(span("hello /new") == nil, "only a draft that opens with it is a command")
        #expect(span(" /new") == nil)
    }

    @MainActor
    @Test("a command the autocomplete offers is highlighted, aliases included; unknown, hidden and unsupported ones stay plain")
    func commands() async {
        let model = await model()
        #expect(texts(model.highlights(in: "/new"), in: "/new") == ["/new"])
        #expect(model.highlights(in: "/new").first?.kind == .command)
        #expect(texts(model.highlights(in: "/Undo 3"), in: "/Undo 3") == ["/Undo"], "case does not matter")
        #expect(texts(model.highlights(in: "/reset"), in: "/reset") == ["/reset"], "an alias counts")
        #expect(model.highlights(in: "/work-log now").first?.kind == .skill)
        #expect(model.highlights(in: "/foo").isEmpty, "unknown")
        #expect(model.highlights(in: "/ne").isEmpty, "a half-typed command")
        #expect(model.highlights(in: "/clear").isEmpty, "terminal-only commands are hidden")
        #expect(model.highlights(in: "/reload-mcp").isEmpty, "unhandled commands are hidden")
        #expect(model.highlights(in: "run /new").isEmpty)
    }

    @MainActor
    @Test("nothing is highlighted before the catalog has loaded")
    func beforeCatalog() {
        let model = ComposerSuggestionsModel(
            service: FakeGateway(), scope: { .init(runtimeID: "rt1", profile: nil) }, sleep: { _ in }, debounce: .zero
        )
        #expect(model.highlights(in: "/new").isEmpty)
        #expect(model.catalogRevision == 0)
    }

    @Test("references follow the server's grammar: kinds, values, quoting, trailing punctuation")
    func references() {
        func spans(_ draft: String) -> [String] { ComposerHighlights.referenceSpans(in: draft).map { String(draft[$0]) } }
        #expect(spans("read @file:src/App.swift now") == ["@file:src/App.swift"])
        #expect(spans("@file:src/App.swift:10-20, ok") == ["@file:src/App.swift:10-20"])
        #expect(spans("see @folder:Sources/ and @url:https://example.com/a?b=1.") == ["@folder:Sources/", "@url:https://example.com/a?b=1"])
        #expect(spans("what changed? @diff @staged") == ["@diff", "@staged"])
        #expect(spans("(see @file:a.py)") == ["@file:a.py"], "an unbalanced closer is not part of the value")
        #expect(spans("@file:\"my notes.md\" please") == ["@file:\"my notes.md\""])
        #expect(spans("@file: still typing").isEmpty, "no value yet")
        #expect(spans("@diffs mail me@file:x").isEmpty, "a longer word, a mid-word @")
        #expect(spans("plain text").isEmpty)
    }

    @MainActor
    @Test("agent mentions of the roster are highlighted, never the chat's own agent, an unknown name, code or an e-mail address")
    func mentions() async {
        let roster = [
            BotProfile(name: "default", isDefault: true), BotProfile(name: "scout", meta: BotMeta(title: "Scout")),
            BotProfile(name: "scribe"),
        ]
        let model = await model(roster: roster)
        let draft = "ask @scout and @Scribe, not @nobody or me@scout.io or `@scout` or @default"
        let found = model.highlights(in: draft)
        #expect(texts(found, in: draft) == ["@scout", "@Scribe"])
        #expect(found.allSatisfy { $0.kind == .agent })

        let ownModel = await self.model(roster: roster, active: "scout")
        let own = "ask @scout and @scribe"
        #expect(texts(ownModel.highlights(in: own), in: own) == ["@scribe"], "an agent is not a mention of itself")
    }

    @MainActor
    @Test("a command, a reference and a mention in one draft come back in order")
    func together() async {
        let roster = [BotProfile(name: "scout"), BotProfile(name: "default", isDefault: true)]
        let model = await model(roster: roster)
        let draft = "/new check @file:a.txt with @scout"
        let found = model.highlights(in: draft)
        #expect(texts(found, in: draft) == ["/new", "@file:a.txt", "@scout"])
        #expect(found.map(\.kind) == [.command, .reference, .agent])
    }

    @Test("the catalog resolves an alias to its command and knows nothing of other words")
    func catalogLookup() {
        #expect(catalog.entry(forCommand: "/RESET")?.command == "/new")
        #expect(catalog.entry(forCommand: "/retry")?.command == "/retry")
        #expect(catalog.entry(forCommand: "/nothing") == nil)
    }
}
