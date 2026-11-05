import Foundation

/// How a profile (agent) name becomes the `profile` scope of a request.
public enum ProfileScope {
    /// `profile=all` on `listSessions`: one merged list across every profile (`/api/profiles/sessions`).
    public static let all = "all"

    /// The default agent is the server's unscoped profile: `nil`, `""` and `"default"` are all `nil`.
    public static func normalized(_ name: String?) -> String? {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty || trimmed == "default" ? nil : trimmed
    }
}

/// A stored session within its profile. Session ids are only unique within one profile's store, so everything the app
/// remembers per chat (pins, cached transcripts, model snapshots) is keyed by this, per server.
public struct SessionKey: Hashable, Sendable, Codable {
    public var id: String
    /// `""` is the default profile.
    public var profile: String

    public init(id: String, profile: String?) {
        self.id = id
        self.profile = ProfileScope.normalized(profile) ?? ""
    }

    public init(_ session: SessionSummary) {
        self.init(id: session.id, profile: session.profile)
    }

    enum CodingKeys: String, CodingKey { case id, profile }

    /// Keys stored before profiles were merged used `"default"` for the default profile: they decode as `""`.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id), profile: try c.decodeIfPresent(String.self, forKey: .profile))
    }

    /// A single string for dictionary-backed storage. The default profile's keys are the bare session id, exactly what
    /// stores wrote before profiles were merged, so existing entries stay valid without a rewrite.
    public var storageKey: String { profile.isEmpty ? id : "\(profile)/\(id)" }
}
