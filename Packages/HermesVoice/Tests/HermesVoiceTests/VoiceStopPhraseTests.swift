import Foundation
import Testing

import HermesCore
@testable import HermesVoice

struct VoiceStopPhraseTests {
    private func matches(_ text: String, _ phrases: VoiceStopPhrases = .builtIn) -> Bool {
        VoiceStopPhrase.matches(text, phrases: phrases)
    }

    @Test(arguments: ["stop", "Stop", "STOP", "stop.", "stop!", " stop ", "stop…"])
    func matchesBareStopCommands(phrase: String) {
        #expect(matches(phrase))
    }

    @Test(arguments: [
        "stop listening", "stop it", "please stop", "stop please", "that's all", "that is all", "never mind",
        "nevermind", "end conversation", "end the conversation", "goodbye", "bye", "cancel",
    ])
    func matchesMultiWordStopPhrases(phrase: String) {
        #expect(matches(phrase))
    }

    @Test(arguments: ["hermes stop", "hey hermes stop", "hey hermes, stop", "ok stop", "okay stop"])
    func matchesStopCommandsAddressedToHermes(phrase: String) {
        #expect(matches(phrase))
    }

    @Test(arguments: [
        "stop the docker container", "how do I stop a running process", "can you stop the deployment",
        "stop the music and play something else", "don't stop now", "the bus stop is closed",
    ])
    func doesNotMatchSubstantiveRequestsContainingStop(phrase: String) {
        #expect(!matches(phrase))
    }

    @Test(arguments: ["", "  ", "hermes", "hey hermes", "ok", "okay", "hey"])
    func doesNotMatchBareAddressWordsOrEmptyInput(phrase: String) {
        #expect(!matches(phrase))
    }

    @Test(arguments: ["hello", "yes", "what time is it", "thanks"])
    func doesNotMatchUnrelatedShortUtterances(phrase: String) {
        #expect(!matches(phrase))
    }

    @Test func honoursConfiguredPhrasesInAnyLanguage() {
        let config = VoiceStopPhrases.custom(["отбой", "стоп", "stop"])
        #expect(matches("отбой", config))
        #expect(matches("Стоп!", config))
        #expect(matches("hermes отбой", config))
        #expect(!matches("stop the docker container", config))
        // Built-in English extras are NOT active when the key is set.
        #expect(!matches("goodbye", config))
    }

    @Test func matchesConfiguredPhrasesRegardlessOfUnicodeFormAndScriptPunctuation() {
        let config = VoiceStopPhrases.custom(["отбой", "стоп", "停止"])
        #expect(matches("Отбой.".decomposedStringWithCanonicalMapping, config))
        #expect(matches("«Стоп»", config))
        #expect(matches("停止。", config))
        #expect(!matches("стоп машина", config))
    }

    @Test func matchesTheBuiltInListWithTypographicApostrophes() {
        #expect(matches("That’s all."))
    }

    @Test func disabledListNeverMatches() {
        #expect(!matches("stop", .disabled))
        #expect(!matches("отбой", .disabled))
        #expect(!matches("stop", .custom([])))
    }
}
