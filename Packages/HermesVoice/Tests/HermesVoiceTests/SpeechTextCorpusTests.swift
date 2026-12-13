import Foundation
import Testing

@testable import HermesVoice

/// The shared corpus both speech normalizers must agree on (#119207): the identical file is loaded by the server's
/// tests. Policy: identifier-dense tokens are silence, never hardcoded English placeholder words (#86602); ordinary
/// prose, emails, dates and ratios pass verbatim.
struct SpeechTextCorpusTests {
    private struct PureCorpusCase: Sendable {
        var text: String
        var mustNotContain: [String]
        var mustContain: [String]
    }

    private static func load(_ key: String) throws -> [PureCorpusCase] {
        let url = try #require(Bundle.module.url(forResource: "identifier_speech_corpus", withExtension: "json", subdirectory: "Fixtures"))
        let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let rows = try #require(root[key] as? [[Any]])
        return try rows.map { row in
            let text = try #require(row[0] as? String)
            if key == "identifier_tokens" {
                return PureCorpusCase(
                    text: text,
                    mustNotContain: try #require(row[1] as? [String]),
                    mustContain: try #require(row[2] as? [String])
                )
            }
            return PureCorpusCase(text: text, mustNotContain: [], mustContain: try #require(row[1] as? [String]))
        }
    }

    @Test func silencesIdentifierTokensWhileTheProseAroundThemSurvives() throws {
        let cases = try Self.load("identifier_tokens")
        #expect(cases.count == 7)
        for item in cases {
            let spoken = SpeechText.sanitize(item.text)
            for needle in item.mustNotContain {
                #expect(!spoken.contains(needle), "\(needle) leaked from \(item.text): \(spoken)")
            }
            for needle in item.mustContain {
                #expect(spoken.contains(needle), "\(needle) lost from \(item.text): \(spoken)")
            }
        }
    }

    @Test func passesOrdinarySpeechThroughUntouched() throws {
        let cases = try Self.load("pass_through_tokens")
        #expect(cases.count == 6)
        for item in cases {
            let spoken = SpeechText.sanitize(item.text)
            for needle in item.mustContain {
                #expect(spoken.contains(needle), "\(needle) lost from \(item.text): \(spoken)")
            }
        }
    }

    @Test func filenamesNeverSpellOutCharacterByCharacter() {
        let spoken = SpeechText.sanitize("Saved peyton-sample-20260922.wav and peyton-sample-20260922.ogg.")
        #expect(!spoken.contains(".wav"))
        #expect(!spoken.contains(".ogg"))
        #expect(!spoken.contains("peyton"))
        #expect(spoken.contains("Saved"))
    }

    @Test func codeFencesAndInlineCodeKeepWorkingAlongsideTheIdentifierPass() {
        #expect(SpeechText.sanitize("Here is code:\n```ts\nconst x = 1\n```\nDone.") == "Here is code. Done.")
        #expect(SpeechText.sanitize("Use `git status` after the change.") == "Use git status after the change.")
    }
}
