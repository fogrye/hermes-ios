import Foundation
import Testing

import HermesCore
@testable import HermesWatchKit

@MainActor
struct WatchPresentationTests {
    // MARK: Recent chat titles

    @Test func titleIsTheTrimmedTitle() {
        let session = SessionSummary(id: "1", title: "  Docker prune \n", preview: "other")
        #expect(WatchAppModel.title(of: session) == "Docker prune")
    }

    @Test func blankTitleFallsBackToThePreview() {
        #expect(WatchAppModel.title(of: SessionSummary(id: "1", title: "   ", preview: "How much space?")) == "How much space?")
        #expect(WatchAppModel.title(of: SessionSummary(id: "1", title: nil, preview: "Hi")) == "Hi")
    }

    @Test func untitledSessionWhenNothingReadable() {
        #expect(WatchAppModel.title(of: SessionSummary(id: "1", title: "", preview: " \n")) == "Untitled session")
        #expect(WatchAppModel.title(of: SessionSummary(id: "1")) == "Untitled session")
    }

    // MARK: Waveform

    @Test func silenceDrawsTheFloorAndLoudnessFillsTheBar() {
        #expect(WatchAppModel.bar(for: 0) == WatchAppModel.floorBar)
        #expect(abs(WatchAppModel.bar(for: 1) - 1) < 1e-9)
    }

    @Test func barsGrowWithLevelAndQuietSpeechStaysVisible() {
        let levels: [Float] = [0, 0.05, 0.1, 0.3, 0.6, 1]
        let bars = levels.map(WatchAppModel.bar(for:))
        #expect(bars == bars.sorted())
        #expect(WatchAppModel.bar(for: 0.05) > 2 * WatchAppModel.floorBar)
    }

    @Test func outOfRangeMeterLevelsAreClamped() {
        #expect(WatchAppModel.bar(for: -3) == WatchAppModel.bar(for: 0))
        #expect(WatchAppModel.bar(for: 7) == WatchAppModel.bar(for: 1))
    }

    @Test func flatWaveformIsFourteenFloorBars() {
        #expect(WatchAppModel.flatWaveform == [Double](repeating: WatchAppModel.floorBar, count: 14))
    }

    // MARK: Approval phrase read aloud

    private static func approval(command: String = "", description: String = "", tool: String? = nil) -> ApprovalRequest {
        ApprovalRequest(
            id: "srq-1", sessionID: nil, command: command, description: description, choices: [.once, .deny], toolName: tool
        )
    }

    @Test func approvalPhraseUsesTheFirstNonBlankCommandLineWithCollapsedSpaces() {
        let request = Self.approval(command: "\n  \n docker   image\tprune -a \nrm -rf /")
        #expect(WatchVoiceHost.spokenSummary(of: request) == "run the command docker image prune -a")
    }

    @Test func approvalPhraseAddsTheReasonInParentheses() {
        let request = Self.approval(command: "docker prune", description: " removes images ")
        #expect(WatchVoiceHost.spokenSummary(of: request) == "run the command docker prune (removes images)")
    }

    @Test func longCommandIsCutAtAWordBoundaryWithinEightyCharacters() {
        let words = (1...30).map { "word\($0)" }.joined(separator: " ")
        let phrase = WatchVoiceHost.spokenSummary(of: Self.approval(command: words))
        let spoken = phrase.replacingOccurrences(of: "run the command ", with: "")
        #expect(spoken.count <= 80)
        #expect(words.hasPrefix(spoken))
        #expect(words.dropFirst(spoken.count).first == " ")
    }

    @Test func approvalWithoutACommandNamesTheToolThenTheReasonThenJustContinues() {
        #expect(WatchVoiceHost.spokenSummary(of: Self.approval(tool: " browser ")) == "use browser")
        #expect(WatchVoiceHost.spokenSummary(of: Self.approval(description: "edit a file")) == "edit a file")
        #expect(WatchVoiceHost.spokenSummary(of: Self.approval()) == "continue")
    }

    // MARK: Error text

    @Test func gatewayAndNetworkFailuresReadAsOffline() {
        #expect(WatchVoiceText.describe(GatewayError.notConnected) == WatchVoiceText.offline)
        #expect(WatchVoiceText.describe(GatewayError.timeout(method: "x")) == WatchVoiceText.offline)
        #expect(WatchVoiceText.describe(GatewayError.closed(code: 1006)) == WatchVoiceText.offline)
        #expect(WatchVoiceText.describe(URLError(.notConnectedToInternet)) == WatchVoiceText.offline)
    }

    @Test func serverMessageIsShownUnlessEmpty() {
        #expect(WatchVoiceText.describe(GatewayError.rpc(code: 4000, message: "Session busy")) == "Session busy")
        #expect(WatchVoiceText.describe(GatewayError.rpc(code: 4000, message: "")) == WatchVoiceText.offline)
    }
}
