import Foundation
import HermesCore

/// Why a message with pictures or files did not go out: worded for the user, and kept with the diagnostics reports
/// (Settings → Diagnostics) so that a phone can tell what happened. It holds types and sizes, never content or names.
nonisolated struct UploadFailure: Encodable, Equatable, Sendable {
    enum Stage: String, Encodable, Sendable {
        /// A stored picture could not be read back from the host to be sent again.
        case read
        /// The host did not take a picture or file.
        case upload
        /// Everything was uploaded; the message itself did not go out.
        case send
    }

    struct Item: Encodable, Equatable, Sendable {
        var type: String
        var bytes: Int?

        var isPicture: Bool { type.hasPrefix("image") }
    }

    var stage: Stage
    /// Which attachment failed, counted from 1, when it is known.
    var failed: Int?
    var items: [Item]
    /// The error as the client had it: the server's code and words, a timeout, a closed socket.
    var error: String
    /// The same in the user's words.
    var reason: String

    init(stage: Stage, failed: Int? = nil, items: [Item], error: any Error) {
        self.stage = stage
        self.failed = failed
        self.items = items
        self.error = String(describing: error)
        reason = switch error {
        case GatewayError.rpc(_, let message): "Hermes refused it: \(message)"
        case GatewayError.timeout: "Hermes didn't respond in time. The connection may be too slow."
        default: ErrorText.describe(error, subject: "picture")
        }
    }

    var message: String {
        let noun = items.allSatisfy(\.isPicture) ? "picture" : "file"
        let subject = if items.count == 1 {
            "The \(noun)"
        } else if let failed {
            "\(noun.capitalized) \(failed) of \(items.count)"
        } else {
            "A \(noun)"
        }
        return switch stage {
        case .read: "\(subject) couldn't be read back from Hermes: \(reason)"
        case .upload: "\(subject) wasn't uploaded: \(reason)"
        case .send: "The message with your \(noun)\(items.count == 1 ? "" : "s") wasn't sent: \(reason)"
        }
    }
}
