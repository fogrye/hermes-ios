import Foundation

/// Live-dashboard settings from the environment. Integration tests run only with `HERMES_LIVE=1` (set by
/// `scripts/test.sh live`, never by hand-exported variables) and a complete URL, username and password.
struct LiveDashboardConfiguration {
    let baseURL: String
    let username: String
    let password: String

    /// For tests that write (create and delete a session, spend a model turn): additionally `HERMES_LIVE_TURN=1`, which
    /// `scripts/test.sh live` sets only together with `HERMES_UITEST_MUTATE_URL`, pointing the URL at that throwaway dashboard.
    static var turn: Self? {
        ProcessInfo.processInfo.environment["HERMES_LIVE_TURN"] == "1" ? current : nil
    }

    static var current: Self? {
        let env = ProcessInfo.processInfo.environment
        guard env["HERMES_LIVE"] == "1",
              let url = env["HERMES_LIVE_URL"], !url.isEmpty,
              let username = env["HERMES_LIVE_USERNAME"], !username.isEmpty,
              let password = env["HERMES_LIVE_PASSWORD"], !password.isEmpty
        else { return nil }
        return Self(baseURL: url, username: username, password: password)
    }
}
