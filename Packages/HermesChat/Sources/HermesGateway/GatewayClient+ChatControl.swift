import Foundation
import HermesCore

// MARK: - ChatControlServicing

extension GatewayClient {
    /// `session.compress` rebuilds the transcript with an LLM summary: it legitimately takes minutes on a long chat.
    static let compressTimeout: Duration = .seconds(300)

    public func busyMode(runtimeID: String) async throws -> BusyInputMode {
        let result = try await call("config.get", .object(["session_id": .string(runtimeID), "key": .string("busy")]))
        return BusyInputMode(serverValue: result["value"]?.stringValue)
    }

    public func steer(runtimeID: String, text: String) async throws -> CorrectionStatus {
        try await correction("session.steer", runtimeID: runtimeID, text: text)
    }

    public func redirect(runtimeID: String, text: String) async throws -> CorrectionStatus {
        try await correction("session.redirect", runtimeID: runtimeID, text: text)
    }

    private func correction(_ method: String, runtimeID: String, text: String) async throws -> CorrectionStatus {
        let result = try await call(method, .object(["session_id": .string(runtimeID), "text": .string(text)]))
        return result["status"]?.stringValue.flatMap(CorrectionStatus.init(rawValue:)) ?? .rejected
    }

    public func submit(runtimeID: String, text: String, truncating truncation: Truncation) async throws -> SubmitReceipt {
        // Like Desktop's row-id rewind: `confirm_empty_truncate` is always sent (the gateway only looks at it when the cut
        // would leave nothing, i.e. when the first user turn is regenerated or edited, and ignores it otherwise).
        var params: [String: JSONValue] = [
            "session_id": .string(runtimeID), "text": .string(text),
            "truncate_before_row_id": .number(Double(truncation.rowID)), "confirm_truncate": .bool(true),
            "confirm_empty_truncate": .bool(true),
        ]
        if truncation.confirmedDeep { params["confirm_deep_truncate"] = .bool(true) }
        let result: JSONValue
        do {
            result = try await call("prompt.submit", .object(params))
        } catch GatewayError.rpc(code: 4000, message: let message) where message.contains("confirm_deep_truncate") {
            // A server from before the deep-cut confirmation rejects the field at admission: the user already agreed.
            params["confirm_deep_truncate"] = nil
            result = try await call("prompt.submit", .object(params))
        }
        return Self.receipt(from: result)
    }

    static func receipt(from result: JSONValue) -> SubmitReceipt {
        let status = result["status"]?.stringValue.flatMap(SubmitReceipt.Status.init(rawValue:)) ?? .streaming
        let survivors = (result["survivor_user_row_ids"]?.arrayValue ?? []).map(\.intValue)
        return SubmitReceipt(status: status, userRowID: result["user_row_id"]?.intValue, survivorUserRowIDs: survivors)
    }

    public func undo(runtimeID: String) async throws -> Int {
        let result = try await call("session.undo", .object(["session_id": .string(runtimeID), "intent": .string("undo")]))
        return result["removed"]?.intValue ?? 0
    }

    public func compress(runtimeID: String, focus: String?) async throws -> CompressionResult {
        var params: [String: JSONValue] = ["session_id": .string(runtimeID)]
        if let focus, !focus.isEmpty { params["focus_topic"] = .string(focus) }
        let result = try await call("session.compress", .object(params), timeout: Self.compressTimeout)
        return CompressionResult(json: result)
    }

    public func branch(runtimeID: String, messageCount: Int?) async throws -> BranchedSession {
        var params: [String: JSONValue] = ["session_id": .string(runtimeID)]
        let method: String
        if let messageCount {
            params["count"] = .number(Double(messageCount))
            method = "session.branch"
        } else {
            method = "session.branch_whole"
        }
        let result = try await call(method, .object(params))
        guard let runtime = result["session_id"]?.stringValue, let stored = result["stored_session_id"]?.stringValue else {
            throw GatewayError.decoding("\(method): missing session ids")
        }
        return BranchedSession(
            runtimeID: runtime, storedID: stored, title: result["title"]?.stringValue ?? "",
            parentID: result["parent"]?.stringValue, messageCount: result["message_count"]?.intValue ?? 0
        )
    }

    public func usage(runtimeID: String) async throws -> SessionUsage {
        SessionUsage(json: try await call("session.usage", .object(["session_id": .string(runtimeID)])))
    }

    public func contextBreakdown(runtimeID: String) async throws -> ContextBreakdown {
        ContextBreakdown(json: try await call("session.context_breakdown", .object(["session_id": .string(runtimeID)])))
    }

    // MARK: Slash commands and `@` references

    private static func scope(runtimeID: String?, profile: String?) -> [String: JSONValue] {
        if let runtimeID { return ["session_id": .string(runtimeID)] }
        if let profile { return ["profile": .string(profile)] }
        return [:]
    }

    public func commandCatalog(runtimeID: String?, profile: String?) async throws -> CommandCatalog {
        CommandCatalog(json: try await call("commands.catalog", .object(Self.scope(runtimeID: runtimeID, profile: profile))))
    }

    public func completeSlash(text: String, runtimeID: String?, profile: String?) async throws -> SlashCompletions {
        var params = Self.scope(runtimeID: runtimeID, profile: profile)
        params["text"] = .string(text)
        return SlashCompletions(json: try await call("complete.slash", .object(params)))
    }

    public func completePath(word: String, runtimeID: String?, profile: String?) async throws -> [PathSuggestion] {
        var params = Self.scope(runtimeID: runtimeID, profile: profile)
        params["word"] = .string(word)
        let result = try await call("complete.path", .object(params))
        return (result["items"]?.arrayValue ?? []).compactMap(PathSuggestion.init(json:))
    }

    public func runSlash(runtimeID: String, name: String, argument: String) async throws -> SlashOutcome {
        let command = argument.isEmpty ? name : "\(name) \(argument)"
        do {
            let params: JSONValue = .object(["session_id": .string(runtimeID), "command": .string(command)])
            let result = try await call("slash.exec", params, timeout: Self.compressTimeout)
            if let outcome = SlashOutcome(json: result) { return outcome }
            throw GatewayError.decoding("slash.exec: unrecognised answer")
        } catch let error as GatewayError {
            // Skills, bundles and quick commands are not the slash worker's: `command.dispatch` knows them. Its "not a
            // quick/plugin/bundle/skill command" is routing noise, so the worker's own failure wins then.
            guard case .rpc = error else { throw error }
            do {
                let result = try await call("command.dispatch", .object([
                    "session_id": .string(runtimeID), "name": .string(name), "arg": .string(argument),
                ]))
                if let outcome = SlashOutcome(json: result) { return outcome }
            } catch let dispatchError as GatewayError {
                if case let .rpc(code, _) = dispatchError, code == 4018 { throw error }
                throw dispatchError
            }
            throw error
        }
    }

    public func attachHostImage(runtimeID: String, path: String) async throws {
        _ = try await call("image.attach", .object(["session_id": .string(runtimeID), "path": .string(path)]))
    }
}
