import Foundation
import HermesCore

/// User-facing text for failed calls: the one place that words transport and server errors.
enum ErrorText {
    /// `subject` names what a 404 means ("session", "agent", …).
    nonisolated static func describe(_ error: any Error, subject: String = "session") -> String {
        switch error {
        case let refusal as SessionMutationRefusal:
            return refusal.userMessage
        case let error as GatewayError:
            switch error {
            case .notConnected, .closed: return "Not connected to Hermes."
            case .timeout: return "Hermes didn't respond in time."
            case let .rpc(_, message): return message
            case .decoding: return "Hermes sent an unexpected response."
            }
        case let error as DashboardError:
            switch error {
            case let .http(_, detail): return detail ?? "The request failed."
            case .unreachable: return "Hermes can't be reached."
            case .notFound: return "That \(subject) no longer exists."
            case .decoding: return "Hermes sent an unexpected response."
            case let .conflict(message), let .transcriptionUnavailable(message): return message
            }
        case let error as AuthError where error == .sessionExpired:
            return "Your session expired. Sign in again."
        case let error as AuthError where error == .proxySessionExpired:
            return "Your sign-in proxy session expired. Sign in to the proxy again."
        default:
            return "Something went wrong."
        }
    }

    /// A failed cron call; `.schedule` belongs under the Schedule field.
    nonisolated static func describe(_ failure: CronFailure) -> String {
        switch failure {
        case let .schedule(text): "\(text). Try 0 9 * * *, every 2h or weekdays at 9am."
        case .alreadyRunning: "This job is already running."
        case .gone: "This job no longer exists. It may have been deleted elsewhere."
        case .storeNotReady: "The agent's session store is not ready yet. Start its gateway and try again."
        case .unreachable: "Hermes can't be reached."
        case .sessionExpired: "Your session expired. Sign in again."
        case let .rejected(detail): detail ?? "The server refused the change."
        case .unknown: "Something went wrong."
        }
    }
}
