import Testing
@testable import HermesCore

@Suite("ServerRequest.isWithdrawn")
struct ServerRequestWithdrawalTests {
    private func approval(id: String = "srq-1", session: String? = "s1", queueID: String? = "q-1") -> ServerRequest {
        .approval(ApprovalRequest(
            id: id, sessionID: session, command: "ls", description: "", choices: [.once, .deny], toolName: nil, approvalRequestID: queueID
        ))
    }

    private let clarify = ServerRequest.clarify(ClarifyRequest(id: "srq-2", sessionID: "s1", questions: []))

    @Test func listedIDsMatchRPCIDOrQueueID() {
        #expect(approval().isWithdrawn(byQueueIDs: ["q-1"], sessionID: "other"))
        #expect(approval().isWithdrawn(byQueueIDs: ["srq-1"], sessionID: nil))
        #expect(!approval().isWithdrawn(byQueueIDs: ["q-9"], sessionID: "s1"))
        #expect(!approval(queueID: nil).isWithdrawn(byQueueIDs: ["q-1"], sessionID: "s1"))
    }

    @Test func emptyListWithdrawsTheSessionsApprovals() {
        #expect(approval().isWithdrawn(byQueueIDs: [], sessionID: "s1"))
        #expect(!approval().isWithdrawn(byQueueIDs: [], sessionID: "s2"))
    }

    @Test func unknownSessionsCountAsMatching() {
        #expect(approval().isWithdrawn(byQueueIDs: [], sessionID: nil))
        #expect(approval(session: nil).isWithdrawn(byQueueIDs: [], sessionID: "s2"))
    }

    @Test func clarifyIsNeverWithdrawn() {
        #expect(!clarify.isWithdrawn(byQueueIDs: [], sessionID: "s1"))
        #expect(!clarify.isWithdrawn(byQueueIDs: ["srq-2"], sessionID: "s1"))
    }
}
