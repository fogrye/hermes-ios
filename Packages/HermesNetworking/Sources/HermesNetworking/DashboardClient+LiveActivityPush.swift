import Foundation
import HermesCore

/// The Live Activity plugin's routes (`LiveActivityPushServicing`). Every one is a *side* request: a server without the plugin
/// answers 404, a refusal from the proxy in front of it is checked against the core API first and never signs the account out.
extension DashboardClient: LiveActivityPushServicing {
    private static let pluginPath = "/api/plugins/hermes-live-activity"

    public func liveActivityPushAvailability() async throws -> LiveActivityPushAvailability {
        let (data, response) = try await send(Call(method: .get, path: Self.pluginPath + "/status", scope: .side))
        switch response.statusCode {
        case 200..<300:
            // Anything that is not the plugin's JSON (a web page where a proxy answers for the route) is no plugin either.
            guard let status = try? decodeJSON(LiveActivityPushStatus.self, from: data) else { return .unavailable }
            return status.availability
        case 401, 403, 404, 405:
            // 404: not installed. 403: installed but not enabled for this profile. Neither is the user's problem.
            return .unavailable
        default:
            try Self.ensureSuccess(data, response)
            return .unavailable
        }
    }

    public func registerLiveActivity(_ registration: LiveActivityRegistration) async throws {
        try await post(.post, "/activities", body: try JSONEncoder().encode(registration))
    }

    public func unregisterLiveActivity(id: String) async throws {
        try await post(.delete, "/activities/\(Self.pathComponent(id))", body: nil)
    }

    public func registerPushToStart(deviceID: String, token: String, environment: PushEnvironment, bundleID: String) async throws {
        let body = try Self.json([
            "token": .string(token), "environment": .string(environment.rawValue), "bundle_id": .string(bundleID),
            // A turn another client started opens an activity here only when this device started or wrote into its chat.
            "scope": .string("own"),
        ])
        try await post(.put, "/devices/\(Self.pathComponent(deviceID))/push-to-start", body: body)
    }

    public func unregisterPushToStart(deviceID: String) async throws {
        try await post(.delete, "/devices/\(Self.pathComponent(deviceID))/push-to-start", body: nil)
    }

    public func liveActivityPresence(deviceID: String, foreground: Bool, activityIDs: [String]) async throws {
        let body = try Self.json([
            "device_id": .string(deviceID), "foreground": .bool(foreground), "activity_ids": .array(activityIDs.map(JSONValue.string)),
        ])
        try await post(.post, "/presence", body: body)
    }

    /// Sends one registration call. A 404 on a delete is success (nothing to remove); everything else that is not 2xx throws.
    private func post(_ method: HTTPMethod, _ route: String, body: Data?) async throws {
        let (data, response) = try await send(Call(method: method, path: Self.pluginPath + route, body: body, scope: .side))
        if method == .delete, response.statusCode == 404 { return }
        try Self.ensureSuccess(data, response)
    }
}
