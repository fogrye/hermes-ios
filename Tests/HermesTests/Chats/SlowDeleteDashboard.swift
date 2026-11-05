import Foundation
import HermesCore
import Synchronization

/// One-shot latch: `wait()` parks until `open()`.
final class Gate: Sendable {
    private struct State {
        var continuation: CheckedContinuation<Void, Never>?
        var isOpen = false
        var isWaiting = false
    }

    private let state = Mutex(State())

    var isWaiting: Bool { state.withLock { $0.isWaiting } }

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeNow = state.withLock { state in
                if state.isOpen { return true }
                state.continuation = continuation
                state.isWaiting = true
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func open() {
        let continuation = state.withLock { state in
            state.isOpen = true
            state.isWaiting = false
            defer { state.continuation = nil }
            return state.continuation
        }
        continuation?.resume()
    }
}

/// Arms one `listSessions` call to be answered late (see `SlowDashboard.listHold`).
final class ListHold: Sendable {
    let gate = Gate()
    private let armed = Mutex(false)
    func arm() { armed.withLock { $0 = true } }
    func takeArmed() -> Bool { armed.withLock { value in defer { value = false }; return value } }
}

/// Forwards to a `FakeDashboard`, with optional gates to hold `deleteSession`, `setPinned` or one `listSessions`
/// call (to test races with in-flight edits and fetches).
struct SlowDeleteDashboard: DashboardServicing {
    let base: FakeDashboard
    var gate: Gate?
    var pinGate: Gate?
    var listHold: ListHold?

    func status() async throws -> ServerStatus { try await base.status() }
    func me() async throws -> UserIdentity { try await base.me() }
    func modelInfo(profile: String?) async throws -> ModelInfo { try await base.modelInfo(profile: profile) }
    func modelOptions(profile: String?) async throws -> ModelOptions { try await base.modelOptions(profile: profile) }
    func listSessions(profile: String?, limit: Int, offset: Int) async throws -> SessionPage {
        // A held call answers with what the server said when it was *issued*, after the gate opens: stale data.
        if let listHold, listHold.takeArmed() {
            let page = try await base.listSessions(profile: profile, limit: limit, offset: offset)
            await listHold.gate.wait()
            return page
        }
        return try await base.listSessions(profile: profile, limit: limit, offset: offset)
    }
    func searchSessions(query: String, profile: String?, limit: Int) async throws -> [SessionSummary] {
        try await base.searchSessions(query: query, profile: profile, limit: limit)
    }
    func messages(sessionID: String, profile: String?) async throws -> [RawMessage] {
        try await base.messages(sessionID: sessionID, profile: profile)
    }
    func setPinned(_ pinned: Bool, sessionID: String, profile: String?) async throws {
        await pinGate?.wait()
        try await base.setPinned(pinned, sessionID: sessionID, profile: profile)
    }
    func setArchived(_ archived: Bool, sessionID: String, profile: String?) async throws {
        try await base.setArchived(archived, sessionID: sessionID, profile: profile)
    }
    func setUnread(_ unread: Bool, sessionID: String, profile: String?) async throws {
        try await base.setUnread(unread, sessionID: sessionID, profile: profile)
    }
    func rename(sessionID: String, title: String?, profile: String?) async throws {
        try await base.rename(sessionID: sessionID, title: title, profile: profile)
    }
    func deleteSession(sessionID: String, profile: String?) async throws {
        await gate?.wait()
        try await base.deleteSession(sessionID: sessionID, profile: profile)
    }
    func media(path: String) async throws -> Data { try await base.media(path: path) }
    func skills(profile: String?) async throws -> [SkillInfo] { try await base.skills(profile: profile) }
    func soul(profile: String) async throws -> String { try await base.soul(profile: profile) }
    func deleteProfile(name: String) async throws -> ProfileDeletion { try await base.deleteProfile(name: name) }
    func transcribe(audio: Data, mimeType: String, profile: String?) async throws -> String {
        try await base.transcribe(audio: audio, mimeType: mimeType, profile: profile)
    }
    func gatewayConnectionURL() async throws -> URL { try await base.gatewayConnectionURL() }
}
