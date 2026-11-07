import HermesChat
import HermesCore
import Testing
@testable import Hermes

/// `@agent` mentions: which agents a message names, the identification note the model receives, how a stored message hides
/// it, and what the composer offers while an `@` is typed. Ports the cases of Desktop's `data.identity.test.ts`.
struct BotMentionsTests {
    private func bot(_ name: String, title: String? = nil, display: String? = nil, isDefault: Bool = false) -> BotProfile {
        BotProfile(name: name, displayName: display, isDefault: isDefault, meta: title.map { BotMeta(title: $0) })
    }

    private var roster: [BotProfile] {
        [
            bot("default", isDefault: true),
            bot("writer", title: "Research Buddy"),
            bot("scout", title: "Dealfinder", display: "Scout"),
            bot("ops"),
        ]
    }

    private func names(_ text: String, active: String? = nil) -> [String] {
        BotMentions.resolve(text, in: roster, active: active).map(\.name)
    }

    @Test func aTagResolvesByProfileNameTitleSlugOrCollapsedTitle() {
        #expect(names("ask @ops to look") == ["ops"])
        #expect(names("hey @research-buddy check this") == ["writer"])
        #expect(names("hey @researchbuddy check this") == ["writer"])
        #expect(names("ping @dealfinder please") == ["scout"])
        #expect(names("ping @SCOUT") == ["scout"])
    }

    @Test func theHermesTagMeansTheDefaultAgentButNeverFromItsOwnChat() {
        #expect(names("@hermes do it", active: "writer") == ["default"])
        #expect(names("@hermes do it").isEmpty, "in the primary agent's own chat (nil profile) it is no handoff to itself")
        #expect(names("@writer do it", active: "writer").isEmpty, "nor is an agent's own name")
    }

    @Test func broadcastsTheHumanAndUnknownWordsAreNotAgents() {
        #expect(names("@all @everyone @user @nobody hello").isEmpty)
        #expect(BotMentions.nameForms("Hermes").isEmpty)
        #expect(BotMentions.nameForms("@everyone").isEmpty)
        #expect(BotMentions.nameForms("").isEmpty)
    }

    @Test func emailAddressesAndCodeAreNotMentions() {
        #expect(names("mail ops@example.com").isEmpty)
        #expect(names("run `@ops` literally").isEmpty)
        #expect(names("```\n@ops\n```").isEmpty)
        #expect(names("```\n@ops\n``` but @scout is real") == ["scout"])
    }

    @Test func aWordTwoAgentsAnswerToNamesNobody() {
        let twins = [bot("a", title: "Helper"), bot("b", title: "Helper"), bot("c")]
        #expect(BotMentions.resolve("@helper hi", in: twins, active: "c").isEmpty)
        #expect(BotMentions.resolve("@a hi", in: twins, active: "c").map(\.name) == ["a"], "the profile name still pins one")
    }

    @Test func severalMentionsKeepTheirOrderAndAppearOnce() {
        #expect(names("@ops then @scout then @ops again") == ["ops", "scout"])
    }

    @Test func theNoteIdentifiesEachAgentAndTellsTheModelToUseMessageAgent() {
        let note = BotMentions.note(for: BotMentions.resolve("@hermes and @research-buddy", in: roster, active: "ops"))
        #expect(note.hasPrefix(MentionNote.prefix))
        #expect(note.contains("@hermes = agent profile \"default\" (\"Hermes\")"))
        #expect(note.contains("@writer = agent profile \"writer\" (\"Research Buddy\")"))
        #expect(note.contains("message_agent"))
        #expect(note.hasSuffix(MentionNote.suffix))
    }

    @Test func aMessageWithoutMentionsIsSentAsTyped() {
        #expect(BotMentions.annotated("just a message", roster: roster, active: nil) == "just a message")
        #expect(BotMentions.annotated("mail ops@example.com", roster: roster, active: nil) == "mail ops@example.com")
    }

    @Test func aStoredMessageShowsWhatTheUserTypedWithoutTheNote() {
        let typed = "@scout have a look at this"
        let sent = BotMentions.annotated(typed, roster: roster, active: nil)
        #expect(sent != typed)
        #expect(UserContentParser.parse(sent).text == typed)
        #expect(MentionNote.strip(sent) == typed)
        // Attachments after the note still parse.
        let withFile = sent + "\n\n@file:/tmp/a.txt"
        let parsed = UserContentParser.parse(withFile)
        #expect(parsed.text == typed)
        #expect(parsed.attachments.count == 1)
    }

    // MARK: Autocomplete

    @Test func typingAnAtOffersAgentsByTagHandleOrAnyName() {
        let all = BotMentions.suggestions(for: "@", in: roster, active: "ops")
        #expect(Set(all.map(\.name)) == ["default", "writer", "scout"], "never the chat's own agent")
        #expect(BotMentions.suggestions(for: "@re", in: roster, active: nil).map(\.name) == ["writer"])
        #expect(BotMentions.suggestions(for: "@heal", in: roster, active: nil).isEmpty)
        #expect(BotMentions.suggestions(for: "@sc", in: roster, active: nil).map(\.name) == ["scout"])
        // A reference like `@file:` is the server's business.
        #expect(BotMentions.suggestions(for: "@file:src", in: roster, active: nil).isEmpty)
    }

    @Test func autocompleteInsertsTheRenamedSlugElseTheHandle() {
        #expect(BotMentions.tag(for: roster[1]) == "research-buddy")
        #expect(BotMentions.tag(for: roster[0]) == "hermes")
        #expect(BotMentions.tag(for: roster[3]) == "ops")
    }
}
