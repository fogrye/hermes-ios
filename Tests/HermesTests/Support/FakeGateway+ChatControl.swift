import Foundation
import HermesCore
import Synchronization

/// Scripted answers of the chat-control calls of `FakeGateway`; every call is also recorded in `FakeGateway.calls`.
final class FakeChatControl: Sendable {
    struct State {
        var busyMode: BusyInputMode = .interrupt
        var correction: CorrectionStatus = .queued
        var redirectStatus: CorrectionStatus = .redirected
        var rewindResult: Result<SubmitReceipt, any Error> = .success(SubmitReceipt(status: .streaming, userRowID: 99))
        var undoRemoved = 2
        var compression = CompressionResult(noop: true, headline: "No changes")
        var breakdown = ContextBreakdown(categories: [], contextUsed: 0, contextMax: 0, contextPercent: 0, isEstimate: false)
        var catalog = CommandCatalog()
        /// `complete.slash` answers by typed text.
        var slashCompletions: [String: SlashCompletions] = [:]
        var pathCompletions: [String: [PathSuggestion]] = [:]
        var slashOutcome: SlashOutcome = .output("ok")
        var branched = BranchedSession(runtimeID: "rt-branch", storedID: "stored-branch", title: "Branch", parentID: nil, messageCount: 2)
        var truncations: [Truncation] = []
        var corrections: [String] = []
        var sideTaskIDs: [String] = ["btw_1", "bg_1", "btw_2", "bg_2"]
        var sideFailure: (any Error)?
        var control = SessionControl(goal: nil)
        var goalResult: ControlActionResult?
    }

    let state = Mutex(State())

    func update(_ body: (inout State) -> Void) {
        state.withLock { body(&$0) }
    }
}

extension FakeGateway {
    private func note(_ call: String) {
        state.withLock { $0.calls.append(call) }
    }

    func busyMode(runtimeID: String) async throws -> BusyInputMode {
        note("busyMode(\(runtimeID))")
        return chat.state.withLock { $0.busyMode }
    }

    func steer(runtimeID: String, text: String) async throws -> CorrectionStatus {
        note("steer(\(runtimeID),\(text))")
        return chat.state.withLock { $0.corrections.append("steer:\(text)"); return $0.correction }
    }

    func redirect(runtimeID: String, text: String) async throws -> CorrectionStatus {
        note("redirect(\(runtimeID),\(text))")
        return chat.state.withLock { $0.corrections.append("redirect:\(text)"); return $0.redirectStatus }
    }

    func submit(runtimeID: String, text: String, truncating truncation: Truncation) async throws -> SubmitReceipt {
        note("rewind(\(runtimeID),\(truncation.rowID),\(truncation.confirmedDeep),\(text))")
        return try chat.state.withLock { state in
            state.truncations.append(truncation)
            return try state.rewindResult.get()
        }
    }

    func undo(runtimeID: String) async throws -> Int {
        note("undo(\(runtimeID))")
        return chat.state.withLock { $0.undoRemoved }
    }

    func compress(runtimeID: String, focus: String?) async throws -> CompressionResult {
        note("compress(\(runtimeID),\(focus ?? "nil"))")
        return chat.state.withLock { $0.compression }
    }

    func branch(runtimeID: String, messageCount: Int?) async throws -> BranchedSession {
        note("branch(\(runtimeID),\(messageCount.map(String.init) ?? "nil"))")
        return chat.state.withLock { $0.branched }
    }

    func usage(runtimeID: String) async throws -> SessionUsage {
        note("usage(\(runtimeID))")
        return SessionUsage()
    }

    func contextBreakdown(runtimeID: String) async throws -> ContextBreakdown {
        note("contextBreakdown(\(runtimeID))")
        return chat.state.withLock { $0.breakdown }
    }

    func commandCatalog(runtimeID: String?, profile: String?) async throws -> CommandCatalog {
        note("catalog(\(runtimeID ?? profile ?? "nil"))")
        return chat.state.withLock { $0.catalog }
    }

    func completeSlash(text: String, runtimeID: String?, profile: String?) async throws -> SlashCompletions {
        note("completeSlash(\(text))")
        return chat.state.withLock { $0.slashCompletions[text] ?? SlashCompletions(items: [], replaceFrom: 1) }
    }

    func completePath(word: String, runtimeID: String?, profile: String?) async throws -> [PathSuggestion] {
        note("completePath(\(word))")
        return chat.state.withLock { $0.pathCompletions[word] ?? [] }
    }

    func runSlash(runtimeID: String, name: String, argument: String) async throws -> SlashOutcome {
        note("slash(\(name),\(argument))")
        return chat.state.withLock { $0.slashOutcome }
    }

    func attachHostImage(runtimeID: String, path: String) async throws {
        note("attachHostImage(\(path))")
    }
}
