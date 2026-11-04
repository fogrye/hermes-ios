import Foundation

/// Live-dashboard settings from the environment. Integration tests skip when `HERMES_LIVE_URL` is unset.
struct LiveDashboardConfiguration {
    let baseURL: String
    let username: String
    let password: String

    static var current: LiveDashboardConfiguration? {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["HERMES_LIVE_URL"], !url.isEmpty else { return nil }
        return LiveDashboardConfiguration(
            baseURL: url,
            username: env["HERMES_LIVE_USERNAME"] ?? "",
            password: env["HERMES_LIVE_PASSWORD"] ?? ""
        )
    }
}
