import Foundation
import Testing

@testable import HermesVoice

struct SpeechTextTests {
    private func sanitize(_ text: String) -> String {
        SpeechText.sanitize(text)
    }

    @Test func doesNotSpeakPlaceholdersForFencedCodeBlocks() {
        #expect(sanitize("Here is code:\n```ts\nconst x = 1\n```\nDone.") == "Here is code. Done.")
    }

    @Test func keepsNormalProseAndInlineCodeReadable() {
        #expect(sanitize("Use `git status` after the change.") == "Use git status after the change.")
    }

    @Test func readsTheTableHeaderNotItsDataBetweenSurroundingHumanText() {
        let text = """
        Here is the quick takeaway: the totals remain unchanged.

        | Item | Value | Notes |
        | --- | ---: | --- |
        | Example A | 10 | first row |
        | Example B | 20 | second row |

        Full detail stays visible on screen.
        """
        #expect(
            sanitize(text)
                == "Here is the quick takeaway: the totals remain unchanged. Item, Value, Notes. Full detail stays visible on screen."
        )
    }

    @Test func speaksANonEnglishReplyWithNoEnglishWordsInjected() {
        let text = """
        对比如下：

        | 模型 | 价格 |
        | --- | ---: |
        | 甲 | 10 |

        代码：
        ```py
        print(1)
        ```
        详情见 https://example.com/docs
        """
        let spoken = sanitize(text)
        #expect(spoken.contains("模型, 价格"))
        #expect(spoken.range(of: "[A-Za-z]", options: .regularExpression) == nil)
    }

    @Test func staysSilentForATableWhoseHeaderCellsAreAllEmpty() {
        let text = """
        Before the table.

        |   |   |
        | --- | --- |
        | a | b |

        After the table.
        """
        #expect(sanitize(text) == "Before the table. After the table.")
    }

    @Test func doesNotStripProseThatMerelyContainsAPipeCharacter() {
        let text = "Use the summary first | keep the table on screen when it matters."
        #expect(sanitize(text) == text)
    }

    @Test func doesNotDuplicatePunctuationAcrossParagraphBreaks() {
        #expect(sanitize("First sentence.\n\nSecond sentence.") == "First sentence. Second sentence.")
    }

    @Test func doesNotSpeakMediaFileLinkTokens() {
        let text = "The files are below.\nMEDIA:/Users/ricardo/Documents/inference-server-shopping-list.xlsx\nBye."
        #expect(sanitize(text) == "The files are below. Bye.")
    }

    @Test func keepsTheSentenceBreakAfterAnInlineMediaToken() {
        #expect(sanitize("See MEDIA:/tmp/report-2026-q3.xlsx. Then reply.") == "See. Then reply.")
    }

    @Test func doesNotSpeakAPlaceholderWordForURLs() {
        #expect(sanitize("See https://example.com/a-huge-page for details") == "See for details")
    }

    @Test func keepsStrikethroughReadableInsteadOfSpeakingTildes() {
        #expect(sanitize("This ~~is~~ old.") == "This is old.")
    }

    @Test func closesAColonOrphanedWhenItsFileLinkIsStripped() {
        #expect(sanitize("The file is below: MEDIA:/tmp/x.py") == "The file is below.")
    }

    @Test func closesAColonThatACodeBlockUsedToFollow() {
        #expect(
            sanitize("One line added to the regex list:\n```ts\nconst x = 1\n```\nBye.")
                == "One line added to the regex list. Bye."
        )
    }

    @Test func closesAColonThatEndsTheSpeakableText() {
        #expect(sanitize("The regex list:") == "The regex list.")
    }

    @Test(arguments: [
        ("markdown emphasis", "**First sentence.**\n\nSecond sentence.", "First sentence. Second sentence."),
        ("a closing quote", "“First sentence.”\n\nSecond sentence.", "“First sentence.” Second sentence."),
        ("a closing parenthesis", "(First sentence.)\n\nSecond sentence.", "(First sentence.) Second sentence."),
    ])
    func doesNotDuplicatePunctuationAfter(label: String, text: String, expected: String) {
        #expect(sanitize(text) == expected, Comment(rawValue: label))
    }

    @Test func readsOnlyTheHeaderOfTablesWithoutLeadingAndTrailingPipes() {
        let text = """
        Main takeaway: total is unchanged.

        Item | Value
        --- | ---:
        Example A | 10
        Example B | 20

        Done.
        """
        #expect(sanitize(text) == "Main takeaway: total is unchanged. Item, Value. Done.")
    }

    @Test func readsOnlyTheHeaderOfTablesNestedInsideBlockquotes() {
        let text = """
        Before the table.

        > | Item | Value |
        > | --- | ---: |
        > | Example A | 10 |
        > | Example B | 20 |

        After the table.
        """
        #expect(sanitize(text) == "Before the table. Item, Value. After the table.")
    }

    @Test func allowsMarkerPaddingPlusThreeSpacesInBlockquotedTables() {
        let text = """
        Before the table.

        >    | Item | Value |
        >    | --- | ---: |
        >    | Example A | 10 |

        After the table.
        """
        #expect(sanitize(text) == "Before the table. Item, Value. After the table.")
    }

    @Test func readsOnlyTheHeaderOfExplicitSingleColumnTables() {
        let text = """
        Before the table.

        | Item |
        | --- |
        | Example A |

        After the table.
        """
        #expect(sanitize(text) == "Before the table. Item. After the table.")
    }

    @Test func preservesRowsOutsideATableBlockquote() {
        let text = """
        > | Item | Value |
        > | --- | ---: |
        > | Example A | 10 |
        Outside | prose
        """
        #expect(sanitize(text) == "Item, Value. Outside | prose")
    }

    @Test func preservesMalformedTablesWithMismatchedColumnCounts() {
        let text = """
        Heading | Detail
        --- | --- | ---
        Keep this prose.
        """
        #expect(sanitize(text).contains("Heading | Detail"))
    }

    @Test func skipsGFMBodyRowsWhoseCellCountsDifferFromTheHeader() {
        let text = """
        Before the table.

        | Item | Value |
        | --- | ---: |
        | Example A |
        | Example B | 20 | ignored |

        After the table.
        """
        #expect(sanitize(text) == "Before the table. Item, Value. After the table.")
    }

    @Test func readsHeadersContainingEscapedPipeCharacters() {
        let text = #"""
        Before the table.

        | Item \| detail | Value |
        | --- | ---: |
        | Example A | 10 |

        After the table.
        """#
        #expect(sanitize(text) == "Before the table. Item detail, Value. After the table.")
    }

    @Test func preservesIndentedCodeThatResemblesATable() {
        let text = "    Item | Value\n    --- | ---\n    Example A | 10"
        #expect(sanitize(text).contains("Item | Value"))
    }
}

struct SpeechTextSentenceTests {
    @Test func emitsCompleteSentencesAndHoldsTheIncompleteTail() {
        let cut = SpeechText.cutSentences("This is the first full sentence. And then it keeps goi", flush: false)
        #expect(cut.sentences == ["This is the first full sentence."])
        #expect(cut.rest == "And then it keeps goi")
    }

    @Test func buffersTooShortFragmentsInsteadOfFiringPerAbbreviation() {
        let cut = SpeechText.cutSentences("e.g. it continues", flush: false)
        #expect(cut.sentences.isEmpty)
        #expect(cut.rest == "e.g. it continues")
    }

    @Test func flushDrainsEverythingIncludingTheTail() {
        let cut = SpeechText.cutSentences("First complete sentence right here. tail bit", flush: true)
        #expect(cut.sentences == ["First complete sentence right here.", "tail bit"])
        #expect(cut.rest.isEmpty)
    }

    @Test func handlesCJKTerminators() {
        let cut = SpeechText.cutSentences("这是一个完整的中文句子，它的长度足够超过最小句子门槛，所以会被切分出来。 下一句", flush: true)
        #expect(cut.sentences[0].contains("。"))
        #expect(cut.sentences.count == 2)
    }

    @Test func cutsAShortCJKOpenerAloneWhenTheBackendSendsAMinimumLength() {
        let text = "记得，叫团团。 然后我们再说第二句话，这一句要长一些才行。 "
        #expect(
            SpeechText.cutSentences(text, flush: false).sentences
                == ["记得，叫团团。 然后我们再说第二句话，这一句要长一些才行。"]
        )
        #expect(
            SpeechText.cutSentences(text, flush: false, minSentenceChars: 6).sentences
                == ["记得，叫团团。", "然后我们再说第二句话，这一句要长一些才行。"]
        )
    }

    @Test func incrementalBufferDoesNotHoldLaterSentencesWhenProseMentionsAThinkingTag() {
        var buffer = IncrementalSpeechSentenceBuffer()
        #expect(buffer.append("Wrap the plan in a <thinking> tag first. ") == ["Wrap the plan in a <thinking> tag first."])
        #expect(
            buffer.append("Then the answer follows here in prose. And a tail")
                == ["Then the answer follows here in prose."]
        )
        #expect(buffer.flush() == ["And a tail"])
        #expect(buffer.flush().isEmpty)
    }

    @Test func incrementalBufferJoinsDeltasAcrossAppends() {
        var buffer = IncrementalSpeechSentenceBuffer()
        #expect(buffer.append("This sentence arrives in sev").isEmpty)
        #expect(buffer.append("eral pieces. Next").count == 1)
        #expect(buffer.flush() == ["Next"])
    }
}
