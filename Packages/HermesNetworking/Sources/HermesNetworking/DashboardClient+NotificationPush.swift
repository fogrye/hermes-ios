import Foundation
import HermesCore

/// The notification routes of the Live Activity plugin (`NotificationPushServicing`). Every one is a *side* request: a server
/// without the plugin answers 404, a refusal from the proxy in front of it is checked against the core API first and never
/// signs the account out.
extension DashboardClient: NotificationPushServicing {
    private static let notificationRoute = "/api/plugins/hermes-live-activity"

    public func notificationAvailability() async throws -> NotificationAvailability {
        let (data, response) = try await send(Call(method: .get, path: Self.notificationRoute + "/status", scope: .side))
        switch response.statusCode {
        case 200..<300:
            guard let status = try? decodeJSON(NotificationPushStatus.self, from: data) else { return .unavailable }
            return status.availability
        case 401, 403, 404, 405:
            return .unavailable
        default:
            try Self.ensureSuccess(data, response)
            return .unavailable
        }
    }

    public func registerNotifications(deviceID: String, _ registration: NotificationRegistration) async throws {
        let prefs = registration.prefs
        let body = try Self.json([
            "token": .string(registration.token),
            "environment": .string(registration.environment.rawValue),
            "bundle_id": .string(registration.bundleID),
            "profiles": .array(registration.profiles.map(JSONValue.string)),
            "prefs": .object([
                "needs_input": .bool(prefs.needsInput), "finished": .bool(prefs.finished),
                "other_client": .bool(prefs.otherClient), "schedule": .bool(prefs.schedule),
            ]),
            "server": .string(registration.server),
            // Only the chats this device started or wrote into (`reportOwnSessions`); a plugin that predates the scope ignores it.
            "scope": .string("own"),
        ])
        try await call(.put, "/devices/\(Self.pathComponent(deviceID))/notifications", body: body)
    }

    public func unregisterNotifications(deviceID: String) async throws {
        try await call(.delete, "/devices/\(Self.pathComponent(deviceID))/notifications", body: nil)
    }

    public func notificationPresence(deviceID: String, foreground: Bool, openSessions: [String]) async throws {
        let body = try Self.json([
            "device_id": .string(deviceID), "foreground": .bool(foreground),
            "open_sessions": .array(openSessions.map(JSONValue.string)),
        ])
        try await call(.post, "/presence", body: body)
    }

    public func reportOwnSessions(deviceID: String, sessionIDs: [String], sent: [String]) async throws -> Bool {
        let body = try Self.json([
            "sessions": .array(sessionIDs.map(JSONValue.string)),
            // Always there, also empty: it is how the plugin knows that this app says what it sends.
            "sent": .array(sent.map(JSONValue.string)),
        ])
        let route = Self.notificationRoute + "/devices/\(Self.pathComponent(deviceID))/own-sessions"
        let (data, response) = try await send(Call(method: .post, path: route, body: body, scope: .side))
        switch response.statusCode {
        case 403, 404, 405: return false  // an older plugin, or none: nothing to report to
        default:
            try Self.ensureSuccess(data, response)
            return true
        }
    }

    /// A 404 on a delete is success (nothing to remove); everything else that is not 2xx throws.
    private func call(_ method: HTTPMethod, _ route: String, body: Data?) async throws {
        let (data, response) = try await send(Call(method: method, path: Self.notificationRoute + route, body: body, scope: .side))
        if method == .delete, response.statusCode == 404 { return }
        try Self.ensureSuccess(data, response)
    }
}
