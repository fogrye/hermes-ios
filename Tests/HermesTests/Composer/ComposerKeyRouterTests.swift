import SwiftUI
import Testing
@testable import Hermes

@Suite("Hardware keyboard – composer keys")
struct ComposerKeyRouterTests {
    private func route(
        _ key: ComposerKey, _ modifiers: EventModifiers = [], _ context: ComposerKeyContext = ComposerKeyContext()
    ) -> ComposerKeyAction {
        ComposerKeyRouter.action(for: key, modifiers: modifiers, context: context)
    }

    private func typed(_ mode: ReturnKeyMode = .sends) -> ComposerKeyContext {
        ComposerKeyContext(mode: mode, canSend: true, draftIsEmpty: false)
    }

    @Test("Return sends, Shift/Option-Return keep the system new line, an empty message swallows Return")
    func returnSends() {
        #expect(route(.return, [], typed()) == .send)
        #expect(route(.return, .shift, typed()) == .system)
        #expect(route(.return, .option, typed()) == .system)
        #expect(route(.return, [], ComposerKeyContext(mode: .sends)) == .swallow)
    }

    @Test("with Return set to a new line only ⌘-Return sends")
    func returnNewline() {
        #expect(route(.return, [], typed(.newline)) == .system)
        #expect(route(.return, .shift, typed(.newline)) == .system)
        #expect(route(.return, .command, typed(.newline)) == .send)
        #expect(route(.return, .command, ComposerKeyContext(mode: .newline)) == .swallow)
    }

    @Test("⌘-Return sends in either mode")
    func commandReturn() {
        #expect(route(.return, .command, typed(.sends)) == .send)
        #expect(route(.return, [.command, .shift], typed(.sends)) == .send)
    }

    @Test("a highlighted suggestion takes Return; without a highlight Return sends")
    func returnAcceptsHighlight() {
        var context = typed()
        context.suggestionCount = 3
        #expect(route(.return, [], context) == .send)
        context.highlighted = 1
        #expect(route(.return, [], context) == .acceptSuggestion(1))
        #expect(route(.return, .command, context) == .send)
    }

    @Test("Tab takes the highlighted suggestion or the first, and is left alone with none")
    func tab() {
        var context = ComposerKeyContext()
        #expect(route(.tab, [], context) == .system)
        context.suggestionCount = 4
        #expect(route(.tab, [], context) == .acceptSuggestion(0))
        context.highlighted = 2
        #expect(route(.tab, [], context) == .acceptSuggestion(2))
        #expect(route(.tab, .shift, context) == .system)
    }

    @Test("arrows move the highlight while suggestions show")
    func arrowsMoveHighlight() {
        var context = ComposerKeyContext()
        context.suggestionCount = 2
        #expect(route(.down, [], context) == .moveHighlight(.down))
        #expect(route(.up, [], context) == .moveHighlight(.up))
    }

    @Test("the cursor wraps and starts at the first row going down, the last going up")
    func cursor() {
        #expect(SuggestionCursor.moved(.down, from: nil, count: 3) == 0)
        #expect(SuggestionCursor.moved(.up, from: nil, count: 3) == 2)
        #expect(SuggestionCursor.moved(.down, from: 2, count: 3) == 0)
        #expect(SuggestionCursor.moved(.up, from: 0, count: 3) == 2)
        #expect(SuggestionCursor.moved(.down, from: 0, count: 0) == nil)
        #expect(SuggestionCursor.clamped(5, count: 3) == 2)
    }

    @Test("Up in an empty composer recalls the last sent message")
    func recall() {
        var context = ComposerKeyContext(lastSent: { "fix the typo" })
        #expect(route(.up, [], context) == .recall("fix the typo"))
        #expect(route(.down, [], context) == .system)
        #expect(route(.up, .shift, context) == .system)
        context.draftIsEmpty = false
        #expect(route(.up, [], context) == .system)
        context.draftIsEmpty = true
        context.hasAttachments = true
        #expect(route(.up, [], context) == .system)
        context.hasAttachments = false
        context.isEditing = true
        #expect(route(.up, [], context) == .system)
    }

    @Test("nothing to recall: a chat with no message sent, or only blanks, leaves Up to the editor")
    func recallNothing() {
        #expect(route(.up, [], ComposerKeyContext(lastSent: { nil })) == .system)
        #expect(route(.up, [], ComposerKeyContext(lastSent: { "  \n" })) == .system)
        #expect(SentRecall.text(draftIsEmpty: true, hasAttachments: false, isEditing: false, lastSent: { "hi" }) == "hi")
    }

    @Test("the history is only asked for when Up could use it")
    func recallIsLazy() {
        var asked = 0
        var context = ComposerKeyContext(lastSent: { asked += 1; return "x" })
        context.draftIsEmpty = false
        _ = route(.up, [], context)
        _ = route(.down, [], context)
        #expect(asked == 0)
    }

    @Test("Escape dismisses suggestions first, cancels an edit second, else is left to the screen")
    func escape() {
        var context = ComposerKeyContext()
        #expect(route(.escape, [], context) == .system)
        context.isEditing = true
        #expect(route(.escape, [], context) == .cancelEdit)
        context.suggestionCount = 2
        #expect(route(.escape, [], context) == .dismissSuggestions)
    }

    @MainActor
    @Test("Return key preference defaults to sending and persists as a word")
    func preference() {
        let defaults = TestDefaults.make()
        #expect(Preferences(defaults: defaults).returnKey == .sends)
        Preferences(defaults: defaults).returnKey = .newline
        #expect(Preferences(defaults: defaults).returnKey == .newline)
        defaults.set("nonsense", forKey: ReturnKeyMode.storageKey)
        #expect(Preferences(defaults: defaults).returnKey == .sends)
    }

    @Test("shortcut chords read like the menu bar and no two commands share one")
    func chords() {
        #expect(AppShortcut.newChatWithAgent.chord == "⇧⌘N")
        #expect(AppShortcut.send.chord == "⌘↩")
        #expect(AppShortcut.stop.chord == "⌘.")
        let all = AppShortcut.allCases.map(\.chord)
        #expect(Set(all).count == all.count)
    }
}
