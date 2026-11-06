import AppIntents
import Foundation
import Synchronization

/// An answer to an approval request given from the Lock Screen. Only the two safe answers exist: "Allow for this
/// chat" and "Always allow" are never offered outside the app.
nonisolated struct ApprovalAnswer: Sendable, Equatable {
    enum Choice: String, Sendable { case once, deny }

    var requestID: String
    var runtimeID: String
    var storedSessionID: String
    /// `""` is the default agent.
    var profile: String
    var choice: Choice
}

/// Hands an answer from an intent to the app. The system runs a `LiveActivityIntent` in the app's own process (it is
/// launched in the background for it when needed), where `HermesApp` installs the handler that answers through the
/// gateway. In the widget extension no handler exists, and an answer given there goes nowhere.
nonisolated enum ApprovalIntentRelay {
    private static let handler = Mutex<(@Sendable (ApprovalAnswer) async -> Void)?>(nil)

    static func install(_ newHandler: @escaping @Sendable (ApprovalAnswer) async -> Void) {
        handler.withLock { $0 = newHandler }
    }

    static var isInstalled: Bool { handler.withLock { $0 != nil } }

    static func deliver(_ answer: ApprovalAnswer) async {
        guard let current = handler.withLock({ $0 }) else { return }
        await current(answer)
    }
}

/// "Allow Once" on the Lock Screen / Dynamic Island. Needs the device unlocked (Face ID, Touch ID or the passcode)
/// before it runs: it lets a command run on the user's computer.
struct AllowApprovalOnceIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Allow Once"
    static let description = IntentDescription("Lets the command that Hermes asked about run this one time.")
    static let isDiscoverable = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Request") var requestID: String
    @Parameter(title: "Runtime session") var runtimeID: String
    @Parameter(title: "Chat") var storedSessionID: String
    @Parameter(title: "Agent") var profile: String

    init() {}

    init(requestID: String, runtimeID: String, storedSessionID: String, profile: String) {
        self.requestID = requestID
        self.runtimeID = runtimeID
        self.storedSessionID = storedSessionID
        self.profile = profile
    }

    func perform() async throws -> some IntentResult {
        await ApprovalIntentRelay.deliver(ApprovalAnswer(
            requestID: requestID, runtimeID: runtimeID, storedSessionID: storedSessionID, profile: profile, choice: .once
        ))
        return .result()
    }
}

/// "Deny" on the Lock Screen / Dynamic Island. Safe without unlocking: the command does not run.
struct DenyApprovalIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Deny"
    static let description = IntentDescription("Refuses the command that Hermes asked about.")
    static let isDiscoverable = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(title: "Request") var requestID: String
    @Parameter(title: "Runtime session") var runtimeID: String
    @Parameter(title: "Chat") var storedSessionID: String
    @Parameter(title: "Agent") var profile: String

    init() {}

    init(requestID: String, runtimeID: String, storedSessionID: String, profile: String) {
        self.requestID = requestID
        self.runtimeID = runtimeID
        self.storedSessionID = storedSessionID
        self.profile = profile
    }

    func perform() async throws -> some IntentResult {
        await ApprovalIntentRelay.deliver(ApprovalAnswer(
            requestID: requestID, runtimeID: runtimeID, storedSessionID: storedSessionID, profile: profile, choice: .deny
        ))
        return .result()
    }
}
