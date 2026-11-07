import Foundation
import HermesCore

// Request construction, response decoding and error helpers shared by `AuthService` and `DashboardClient`.

enum HTTPMethod: String {
    case get = "GET"
    case post = "POST"
    case put = "PUT"
    case patch = "PATCH"
    case delete = "DELETE"
}

extension URLRequest {
    /// A JSON request. `body` is serialized with integers kept as integers (the server fences on `Int`s).
    static func make(
        _ method: HTTPMethod,
        _ url: URL,
        headers: [String: String] = [:],
        json: [String: Any]? = nil,
        timeout: TimeInterval = 30
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method.rawValue
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let json {
            request.httpBody = serializeJSON(json)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }
}

func serializeJSON(_ object: [String: Any]) -> Data {
    (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
}

extension Credential {
    /// Bearer tokens go in `Authorization`; deployment session tokens are sent both ways the dashboard accepts.
    var authorizationHeaders: [String: String] {
        switch self {
        case .none: [:]
        case let .bearer(tokens): ["Authorization": "Bearer \(tokens.accessToken)"]
        case let .sessionToken(token): ["Authorization": "Bearer \(token)", "X-Hermes-Session-Token": token]
        }
    }
}

extension HTTPTransport {
    /// `send` with transport failures mapped to `DashboardError.unreachable` and cancellation preserved.
    func perform(_ request: URLRequest, followRedirects: Bool = false) async throws -> (Data, HTTPURLResponse) {
        try await mappingTransportErrors { try await send(request, followRedirects: followRedirects) }
    }
}

/// Runs `body` with transport failures mapped to `DashboardError.unreachable` and cancellation preserved.
nonisolated(nonsending) func mappingTransportErrors<T>(_ body: () async throws -> T) async throws -> T {
    do {
        return try await body()
    } catch is CancellationError {
        throw CancellationError()
    } catch let error as DashboardError {
        throw error
    } catch let error as URLError {
        if error.code == .cancelled { throw CancellationError() }
        throw DashboardError.unreachable(error.localizedDescription)
    } catch {
        throw DashboardError.unreachable(error.localizedDescription)
    }
}

/// `detail` (string or structured) or `error`/`message` from a JSON error body; nil for empty or non-JSON bodies.
func errorDetail(in data: Data) -> String? {
    guard !data.isEmpty, let value = try? JSONDecoder().decode(JSONValue.self, from: data),
          case let .object(object) = value
    else { return nil }
    for key in ["detail", "message", "error"] {
        guard let field = object[key], !field.isNull else { continue }
        let text = field.prettyPrinted()
        if !text.isEmpty { return text }
    }
    return nil
}

func decodeJSON<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
    do {
        return try JSONDecoder().decode(type, from: data)
    } catch {
        throw DashboardError.decoding("\(type): \(error)")
    }
}

/// `/auth/native/token` and `/auth/native/refresh` payload.
struct NativeTokenResponse: Decodable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Double?
    var provider: String?
    var userID: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresAt = "expires_at"
        case provider
        case userID = "user_id"
    }

    func tokenSet(fallback: TokenSet? = nil) -> TokenSet {
        TokenSet(
            accessToken: accessToken,
            refreshToken: refreshToken ?? fallback?.refreshToken,
            expiresAt: expiresAt.map { Date(timeIntervalSince1970: $0) },
            provider: provider ?? fallback?.provider,
            userID: userID ?? fallback?.userID
        )
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

/// A sign-in proxy (Authelia, Cloudflare Access, oauth2-proxy, …) answering in place of the gateway.
struct ProxyChallenge: Equatable {
    /// The proxy's redirect target, when it redirected.
    var location: URL?

    /// Classifies a response to a JSON API request. Never follows or trusts the response: it only recognises it.
    /// - A redirect to another origin is a proxy sending the browser to its login page (Hermes only redirects within itself).
    /// - An HTML body on 401/403 is a proxy refusing an XHR-style request (Hermes answers those with JSON).
    /// - An HTML body on a success status is a proxy page or SPA shell where JSON was expected; it counts only when
    ///   `htmlSuccessIsChallenge` (always for discovery, only for proxied accounts afterwards: a plain dashboard's
    ///   catch-all route must not sign anyone out).
    static func detect(
        _ response: HTTPURLResponse, data: Data, requestURL: URL, htmlSuccessIsChallenge: Bool
    ) -> Self? {
        switch response.statusCode {
        case 300..<400:
            guard let target = foreignLocation(of: response, requestURL: requestURL) else { return nil }
            return Self(location: target)
        case 401, 403:
            // Authelia answers `Accept: application/json` requests with 401, HTML and the same `Location` it would redirect to.
            guard looksLikeHTML(response, data) else { return nil }
            return Self(location: foreignLocation(of: response, requestURL: requestURL))
        case 200..<300:
            guard htmlSuccessIsChallenge, looksLikeHTML(response, data) else { return nil }
            return Self(location: nil)
        default:
            return nil
        }
    }

    /// The response's `Location` resolved against the request, when it points at another origin.
    private static func foreignLocation(of response: HTTPURLResponse, requestURL: URL) -> URL? {
        guard let header = response.value(forHTTPHeaderField: "Location"),
              let target = URL(string: header, relativeTo: requestURL)?.absoluteURL,
              !target.isSameOrigin(as: requestURL)
        else { return nil }
        return target
    }

    private static func looksLikeHTML(_ response: HTTPURLResponse, _ data: Data) -> Bool {
        if let type = response.value(forHTTPHeaderField: "Content-Type")?.lowercased(), type.contains("html") { return true }
        return data.first { $0 != 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D } == UInt8(ascii: "<")
    }
}

extension URLRequest {
    /// Headers that must never travel to another origin.
    static let credentialHeaders = ["Cookie", "Authorization", "X-Hermes-Session-Token"]
}
