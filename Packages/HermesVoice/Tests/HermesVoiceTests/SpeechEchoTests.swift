import Foundation
import Testing

@testable import HermesVoice

struct SpeechEchoTests {
    @Test func flagsANearVerbatimRepeat() {
        let spoken = "맞아요. 사용자가 마이크를 끄는 게 아니라 앱이 제 음성은 에코 제거로 걸러내고 실제 사용자 음성만 끼어들기로 받아야 해요."
        #expect(SpeechEcho.isEcho(spoken, spoken: spoken))
    }

    @Test func flagsARepeatWithALeadingStutter() {
        #expect(SpeechEcho.isEcho("네 방금 네 방금도 제 답변이 그대로 다시 입력됐어요.", spoken: "네, 방금도 제 답변이 그대로 다시 입력됐어요."))
    }

    @Test func doesNotFlagAnUnrelatedInterjection() {
        #expect(!SpeechEcho.isEcho(
            "actually can you also check my calendar for tomorrow",
            spoken: "The weather today is sunny with a light breeze from the west."
        ))
    }

    @Test func doesNotFlagAShortUnrelatedReply() {
        #expect(!SpeechEcho.isEcho("stop", spoken: "I've finished summarizing the document you shared earlier."))
    }

    @Test func flagsAShortFragmentOfALongerMultiSentenceReply() {
        let spoken = "Sure, here's a summary of what we found. The build failed because of a missing dependency in the "
            + "lockfile. I've already gone ahead and regenerated it, and the tests are passing again locally. Let "
            + "me know if you'd like me to open a PR for this or if you want to review the diff first before I do "
            + "anything else."
        #expect(SpeechEcho.isEcho("Sure, here's a summary of what we found.", spoken: spoken))
    }

    @Test func flagsAFragmentFromTheMiddleOfAReply() {
        let spoken = "The deployment finished successfully. All three services came up healthy, and the smoke tests "
            + "passed without any errors."
        #expect(SpeechEcho.isEcho("the smoke tests passed without any errors", spoken: spoken))
    }

    @Test func doesNotFlagAShortGenuineAcknowledgementInsideTheReply() {
        #expect(!SpeechEcho.isEcho("yes", spoken: "Yes, I can help with that -- let me pull up the details for you."))
    }

    @Test func flagsAFragmentInANoWhitespaceLanguage() {
        let spoken = "部署已经成功完成。所有三个服务都正常运行状态良好,冒烟测试也全部通过,没有发现任何错误。"
        #expect(SpeechEcho.isEcho("所有三个服务都正常运行状态良好", spoken: spoken))
    }

    @Test func treatsEmptyInputsAsNotEcho() {
        #expect(!SpeechEcho.isEcho("", spoken: "hello"))
        #expect(!SpeechEcho.isEcho("hello", spoken: ""))
        #expect(!SpeechEcho.isEcho("", spoken: ""))
    }

    @Test func isCaseAndWhitespaceInsensitive() {
        #expect(SpeechEcho.isEcho(
            "  SURE,   I can help with that   right away.  ",
            spoken: "Sure, I can help with that right away."
        ))
    }

    @Test func honorsACustomThreshold() {
        let spoken = "This is a moderately similar sentence about testing."
        let transcript = "This is a rather different sentence about coding."
        var lenient = VoiceTuning.standard
        lenient.echoThreshold = 0.5
        var strict = VoiceTuning.standard
        strict.echoThreshold = 0.95
        #expect(SpeechEcho.isEcho(transcript, spoken: spoken, tuning: lenient))
        #expect(!SpeechEcho.isEcho(transcript, spoken: spoken, tuning: strict))
    }

    @Test(arguments: [
        ("abcd", "bcde", 0.75),
        ("This is a rather different sentence about coding.", "This is a moderately similar sentence about testing.", 0.693069306930693),
        ("", "", 1.0),
    ])
    func ratioMatchesCPythonDifflib(a: String, b: String, expected: Double) {
        #expect(abs(SpeechEcho.ratio(Array(a.unicodeScalars), Array(b.unicodeScalars)) - expected) < 1e-12)
    }

    @Test func appliesAutojunkToA200PlusElementB() {
        let a = Array("the smoke tests passed without any errors".unicodeScalars)
        let b = Array(String(repeating: "The deployment finished successfully. ", count: 6).lowercased().unicodeScalars)
        #expect(abs(SpeechEcho.ratio(a, b) - 0.02973977695167286) < 1e-12)
    }
}
