import Foundation
import HermesCore
import Testing
@testable import HermesChat
@testable import HermesGateway

/// Frames captured live from a Hermes v0.22.7 dashboard running with `approvals.mode: manual`: the agent ran
/// `chmod -R 777 …`, the server asked for an approval, the answer `{"choice":"once"}` let the turn finish.
/// `active-list-waiting.json` / `resume-open-requests.json` come from a second socket asking while it waited.
@Suite("Manual approval – captured frames")
struct ManualApprovalFixtureTests {
    private let base = Date(timeIntervalSince1970: 2_000_000)

    private func json(_ name: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Fixture.data(name))
    }

    @Test("the server request carries the server's choices and the approval queue id")
    func approvalRequestFrame() throws {
        let frames = try Fixture.frames("turn-with-manual-approval.jsonl")
        let requests = frames.compactMap { frame -> ServerRequest? in
            guard case let .serverRequest(id, method, params) = frame else { return nil }
            return ServerRequestDecoder.decode(id: id, method: method, params: params)
        }
        #expect(requests.count == 1)
        guard case let .approval(approval)? = requests.first else { return fail("approval expected") }
        #expect(approval.id == "srq-a115a7f9e1c5")
        #expect(approval.sessionID == "fd8ceb57")
        #expect(approval.command == "chmod -R 777 /tmp/hermes-approve-probe-dir")
        #expect(approval.description == "world/other-writable permissions")
        #expect(approval.choices == [.once, .session, .always, .deny])
        #expect(approval.approvalRequestID == "b28879451a724c52bea302f1104dc442")
    }

    @Test("replaying the turn: the request is pending while the tool runs, answering it lets the turn finish")
    func turnWithApproval() throws {
        var transcript = ChatTranscript()
        transcript.appendLocalUserMessage(id: "local-1", text: "chmod", attachments: [], at: base)
        transcript.updateDelivery(of: "local-1", to: .sent)
        transcript.setRunning(true, at: base)
        var tick = 0.0
        var pendingAtRequest: [String] = []
        for frame in try Fixture.frames("turn-with-manual-approval.jsonl") {
            tick += 1
            switch frame {
            case let .event(event) where event.sessionID == "fd8ceb57":
                transcript.apply(event, at: base.addingTimeInterval(tick))
            case let .serverRequest(id, method, params):
                guard let request = ServerRequestDecoder.decode(id: id, method: method, params: params) else { continue }
                transcript.receive(request)
                pendingAtRequest = transcript.pendingRequests.map(\.id)
                transcript.resolveRequest(id: request.id)  // the answer the capture sent
            default:
                continue
            }
        }
        #expect(pendingAtRequest == ["srq-a115a7f9e1c5"])
        #expect(transcript.pendingRequests.isEmpty)
        #expect(!transcript.isRunning)
        #expect(transcript.items.map(\.kindName).contains("tool"))
        guard case let .tool(tool)? = transcript.items.first(where: { $0.kindName == "tool" }) else { return fail("tool expected") }
        #expect(tool.context == "chmod -R 777 /tmp/hermes-approve-probe-dir")
        #expect(tool.status == .succeeded)
    }

    @Test("session.active_list marks the session that waits (stored id from session_key)")
    func activeListWaiting() throws {
        let sessions = GatewayClient.activeSessions(in: try json("active-list-waiting.json"))
        #expect(sessions == [ActiveSession(runtimeID: "a9249c06", storedID: "20261105_230242_1c0e72", status: "waiting")])
        #expect(sessions.first?.isAwaitingInput == true)
    }

    @Test("active_list rows without both ids are skipped; other statuses do not wait")
    func activeListRows() throws {
        let rows = try JSONDecoder().decode(JSONValue.self, from: Data(
            #"{"sessions":[{"id":"a","session_key":"s1","status":"working"},{"id":"b","status":"idle"},{"id":"","session_key":"s3"}]}"#.utf8
        ))
        let sessions = GatewayClient.activeSessions(in: rows)
        #expect(sessions == [ActiveSession(runtimeID: "a", storedID: "s1", status: "working")])
        #expect(sessions.first?.isAwaitingInput == false)
    }

    @Test("session.resume of a waiting session reports its open request")
    func resumeOpenRequests() throws {
        let requests = GatewayClient.openRequests(in: try json("resume-open-requests.json"))
        guard case let .approval(approval)? = requests.first, requests.count == 1 else { return fail("one approval expected") }
        #expect(approval.id == "srq-39efc2513578")
        #expect(approval.sessionID == "a9249c06")
        #expect(approval.choices == [.once, .session, .always, .deny])
        #expect(approval.approvalRequestID == "2819901a06dc4bc6a256548fc7592fcc")
    }
}
