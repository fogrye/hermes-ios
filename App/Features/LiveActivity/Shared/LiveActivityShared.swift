import Foundation

/// What the app and the widget extension agree on: the deep link a tap on the activity opens and the shared container
/// that holds agent avatars (the 4 KB of an activity cannot carry a picture).
nonisolated enum LiveActivityShared {
    /// App Group of the app and `HermesWidgets` (`project.yml`, both entitlements).
    static let appGroup = "group.xyz.kuvshynov.hermes"

    static let urlScheme = "hermes"

    /// `hermes://chat?session=<stored id>&profile=<agent>`: opens that chat. Without a session the app just opens.
    static func chatURL(storedSessionID: String?, profile: String?) -> URL {
        var components = URLComponents()
        components.scheme = urlScheme
        components.host = "chat"
        var items: [URLQueryItem] = []
        if let storedSessionID, !storedSessionID.isEmpty { items.append(URLQueryItem(name: "session", value: storedSessionID)) }
        if let profile, !profile.isEmpty { items.append(URLQueryItem(name: "profile", value: profile)) }
        components.queryItems = items.isEmpty ? nil : items
        return components.url ?? URL(string: "\(urlScheme)://chat")!
    }

    /// The chat a `chatURL` names; `nil` for any other URL.
    static func parseChatURL(_ url: URL) -> (storedSessionID: String?, profile: String?)? {
        guard url.scheme == urlScheme, url.host == "chat",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        func value(_ name: String) -> String? {
            components.queryItems?.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 }
        }
        return (value("session"), value("profile"))
    }

    /// Avatar images, one small PNG per agent. Written by the app, read by the widget.
    static var avatarDirectory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("LiveActivity", isDirectory: true)
    }
}
