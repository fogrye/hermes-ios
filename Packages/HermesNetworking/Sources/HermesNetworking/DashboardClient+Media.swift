import Foundation
import HermesCore

/// Picture and file bytes of host paths, as base64 data URLs.
extension DashboardClient {
    /// Image bytes of a host path. `GET /api/media` serves only the images, screenshots and cache of the dashboard's own
    /// home and answers 403 for the images of another agent (`<home>/profiles/<name>/images/…`, where a chat with that
    /// agent stores what it was sent) and 415 for a type outside its list; those paths are read through
    /// `GET /api/fs/read-data-url`, the route Hermes Desktop reads a transcript's pictures with, scoped to the agent the
    /// path belongs to.
    public func media(path: String) async throws -> Data {
        do {
            return try await dataURLBytes(endpoint: "/api/media", path: path)
        } catch let error as DashboardError {
            guard case let .http(status, _) = error, [403, 413, 415].contains(status) else { throw error }
            guard let data = try? await dataURLBytes(
                endpoint: "/api/fs/read-data-url", path: path, extra: [profileItem(Self.profile(ofImagePath: path))]
            ) else { throw error }
            return data
        }
    }

    /// The agent whose image folder holds `path` (`…/profiles/scout/images/upload_1.png` → `scout`); `nil` for any other path.
    static func profile(ofImagePath path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard let index = parts.lastIndex(of: "profiles"), index + 2 < parts.count, parts[index + 2] == "images" else { return nil }
        return String(parts[index + 1])
    }

    public func fileData(path: String) async throws -> Data {
        try await dataURLBytes(endpoint: "/api/files/read", path: path)
    }

    /// The endpoints answer JSON with the file as a base64 data URL (`data_url`; `dataUrl` from `/api/fs/read-data-url`).
    private func dataURLBytes(endpoint: String, path: String, extra: [URLQueryItem] = []) async throws -> Data {
        struct Envelope: Decodable {
            var snake: String?
            var camel: String?
            enum CodingKeys: String, CodingKey {
                case snake = "data_url"
                case camel = "dataUrl"
            }
        }
        let envelope: Envelope = try await getJSON(endpoint, query: [URLQueryItem(name: "path", value: path)] + extra, scope: .side)
        guard let dataURL = envelope.snake ?? envelope.camel else { throw DashboardError.decoding("\(endpoint) returned no data URL") }
        guard let comma = dataURL.firstIndex(of: ","),
              dataURL[..<comma].hasSuffix(";base64"),
              let data = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...]))
        else { throw DashboardError.decoding("\(endpoint) returned a malformed data URL") }
        return data
    }
}
