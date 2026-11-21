import HermesCore
import SwiftUI

/// The connection card: the gateway's `manage_connections` / `manage_catalog` operation ("Enable MCP server", "Install
/// plugin", "Connect account"). One row per target, one verb per row (approve, open the sign-in link, try again), Continue
/// below while a row is unresolved. The operation is the server's: the card only shows its latest frame and sends approvals.
struct ConnectionCard: View, Equatable {
    let request: ConnectionRequest
    /// The expanded "Details" among this card's targets (`RowPresentation.connectionDetailsKey`), kept by the transcript so
    /// the cell grows through the controller's animated update.
    var expansion: Set<String> = []
    var onToggle: (String) -> Void = { _ in }
    let onAnswer: (ConnectionAnswer) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.request == rhs.request && lhs.expansion == rhs.expansion }

    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var isCompact: Bool { verticalSizeClass == .compact }

    var body: some View {
        VStack(alignment: .leading, spacing: isCompact ? Theme.Spacing.s : Theme.Spacing.m) {
            Label {
                Text(PromptCopy.title(of: request))
            } icon: {
                Circle().fill(Theme.needsInput).frame(width: 10, height: 10)
            }
            .font(.system(.subheadline, weight: .semibold))
            .foregroundStyle(Theme.ink)
            if request.isDirectory {
                Text("Pick the apps to connect in Hermes Desktop. This chat carries on when you are done there.")
                    .font(.footnote)
                    .foregroundStyle(Theme.ink2)
            }
            ForEach(Array(request.targets.enumerated()), id: \.element.id) { index, target in
                if index > 0 { Divider().overlay(Theme.hairline) }
                let detailsKey = RowPresentation.connectionDetailsKey(request.opID, target: target.name)
                ConnectionRow(
                    target: target, seq: request.seq, isCompact: isCompact, detailsOpen: expansion.contains(detailsKey),
                    onToggleDetails: { onToggle(detailsKey) }, onAnswer: onAnswer
                )
            }
            if !request.allResolved || request.isDirectory {
                Button { onAnswer(.finish) } label: {
                    Text(request.isDirectory ? "Done" : "Continue").frame(maxWidth: .infinity)
                }
                .buttonStyle(CapsuleChoiceStyle(primary: false, compact: isCompact))
                .accessibilityIdentifier("connection.continue")
            }
        }
        .padding(isCompact ? Theme.Spacing.m : Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CardChrome())
        // One animation for the whole card (not per row): every child of the card moves with the same spring.
        .animation(.smooth(duration: FoldRow.duration), value: expansion)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.connection")
    }
}

private struct ConnectionRow: View {
    let target: ConnectionTarget
    let seq: Int
    let isCompact: Bool
    let detailsOpen: Bool
    let onToggleDetails: () -> Void
    let onAnswer: (ConnectionAnswer) -> Void

    @Environment(\.openURL) private var openURL
    /// The operation's `seq` when the answer was sent: the verbs stay held until a newer frame answers it.
    @State private var sentAtSeq: Int?
    @State private var asksForCredentials = false
    @State private var values: [String: String] = [:]

    private var sending: Bool { sentAtSeq.map { seq <= $0 } ?? false }

    private enum Verb { case approve, open, retry, working, none }

    private var verb: Verb {
        if target.action == "authorize", target.state == .pending { return .none }
        switch target.state {
        case .connected, .skipped, .notConnected: return .none
        case .expired, .failed: return .retry
        case .initiated: return target.connectURL.flatMap(URL.init(string:)) == nil ? .working : .open
        case .pending: return .approve
        }
    }

    private var title: String { target.display ?? target.name }

    var body: some View {
        VStack(alignment: .leading, spacing: isCompact ? Theme.Spacing.xs : Theme.Spacing.s) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                mark
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(.body, weight: .semibold)).foregroundStyle(Theme.ink)
                    if let line = statusLine {
                        Text(line).font(.footnote).foregroundStyle(Theme.ink2)
                    }
                }
                Spacer(minLength: 0)
            }
            if !target.state.isResolved, !isCompact, !detailLines.isEmpty { detailText(detailLines) }
            if asksForCredentials, !target.requiredEnv.isEmpty { credentialFields }
            actions
            if !target.state.isResolved, isCompact { compactDetails }
        }
        .accessibilityElement(children: .contain)
        .task(id: sentAtSeq) {
            // A send that never produced a newer frame (the request failed) lets the verbs back.
            guard sentAtSeq != nil else { return }
            try? await Task.sleep(for: .seconds(10))
            sentAtSeq = nil
        }
    }

    // MARK: Parts

    @ViewBuilder private var mark: some View {
        switch target.state {
        case .connected:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .skipped, .notConnected:
            Image(systemName: "minus.circle").foregroundStyle(Theme.ink3)
        case .failed, .expired:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
        case .initiated:
            ProgressView().controlSize(.small)
        case .pending:
            Image(systemName: "circle").foregroundStyle(Theme.ink3)
        }
    }

    private var statusLine: String? {
        switch target.state {
        case .connected:
            if target.discoveryError != nil { return "Connected · tools unavailable" }
            return target.tools.isEmpty ? PromptCopy.done(target) : "\(PromptCopy.done(target)) · \(PromptCopy.toolCount(target.tools.count))"
        case .skipped: return "Skipped"
        case .failed, .expired: return target.detail ?? "Setup failed"
        case .initiated: return target.connectURL == nil ? (target.detail ?? "Working…") : "Waiting for you to sign in"
        case .pending, .notConnected: return target.summary
        }
    }

    /// What approving runs or contacts, and the backend's instructions. On a phone on its side they fold behind the last row
    /// of the target ("Details ⌄", the card is a third of the screen there); the text opens above that row.
    @ViewBuilder private var compactDetails: some View {
        let lines = detailLines
        if !lines.isEmpty {
            if detailsOpen { detailText(lines).foldContentTransition() }
            FoldRow(
                title: "Details", expandedTitle: "Hide details", isExpanded: detailsOpen, isCompact: true,
                hint: "what approving runs", identifier: "connection.details", action: onToggleDetails
            )
        }
    }

    private var detailLines: [String] {
        var lines: [String] = []
        if let launch = target.launch {
            lines.append(launch.isRemote ? "Connects to: \(launch.target)" : "Runs: \(launch.target)")
            if let cwd = launch.cwd { lines.append("Working dir: \(cwd)") }
            if !launch.env.isEmpty { lines.append("Env: \(launch.env.joined(separator: ", "))") }
        }
        if let instructions = target.instructions { lines.append(instructions) }
        if let error = target.discoveryError { lines.append(error) }
        return lines
    }

    private func detailText(_ lines: [String]) -> some View {
        Text(lines.joined(separator: "\n"))
            .font(Font.meta(.caption))
            .foregroundStyle(Theme.ink2)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var credentialFields: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("Fill in the required credentials first").font(.footnote).foregroundStyle(Theme.ink2)
            ForEach(target.requiredEnv) { field in
                let binding = Binding(
                    get: { values[field.name] ?? field.defaultValue }, set: { values[field.name] = $0 }
                )
                Group {
                    if field.isSecret {
                        SecureField(field.prompt ?? field.name, text: binding)
                    } else {
                        TextField(field.prompt ?? field.name, text: binding)
                    }
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, Theme.Spacing.m)
                .frame(minHeight: isCompact ? 40 : 44)
                .background(Theme.ground, in: RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline) }
                .accessibilityIdentifier("connection.env.\(field.name)")
            }
        }
    }

    private var credentialsComplete: Bool {
        target.requiredEnv.allSatisfy { field in
            !field.isRequired || !(values[field.name] ?? field.defaultValue).trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    @ViewBuilder private var actions: some View {
        switch verb {
        case .none:
            EmptyView()
        case .working:
            EmptyView()
        case .open:
            if let url = target.connectURL.flatMap(URL.init(string:)) {
                Button { openURL(url) } label: { Text("Open in browser").frame(maxWidth: .infinity) }
                    .buttonStyle(CapsuleChoiceStyle(primary: true, compact: isCompact))
                    .accessibilityIdentifier("connection.open.\(target.name)")
            }
        case .approve, .retry:
            HStack(spacing: Theme.Spacing.s) {
                if verb == .approve {
                    Button {
                        sentAtSeq = seq
                        asksForCredentials = false
                        onAnswer(.skip(target.name))
                    } label: { Text("Not now").frame(maxWidth: .infinity) }
                        .buttonStyle(CapsuleChoiceStyle(primary: false, compact: isCompact))
                        .accessibilityIdentifier("connection.skip.\(target.name)")
                }
                Button(action: approve) {
                    Text(approveLabel).lineLimit(1).frame(maxWidth: .infinity)
                }
                .buttonStyle(CapsuleChoiceStyle(primary: true, compact: isCompact))
                .disabled(asksForCredentials && !credentialsComplete)
                .accessibilityIdentifier("connection.\(verb == .approve ? "approve" : "retry").\(target.name)")
            }
            .disabled(sending)
            .opacity(sending ? 0.6 : 1)
        }
    }

    private var approveLabel: String {
        if verb == .retry { return "Try again" }
        return asksForCredentials ? "Connect" : PromptCopy.verb(of: target.action)
    }

    private func approve() {
        if !target.requiredEnv.isEmpty, !asksForCredentials {
            withAnimation(.snappy(duration: 0.25)) { asksForCredentials = true }
            return
        }
        sentAtSeq = seq
        let env = target.requiredEnv.isEmpty ? nil : Dictionary(
            uniqueKeysWithValues: target.requiredEnv.map { ($0.name, values[$0.name] ?? $0.defaultValue) }
        )
        asksForCredentials = false
        onAnswer(.approve(target.name, env: env))
    }
}

/// A masked or typed input of the gateway: a secret value, the `sudo` password, a vault code, the password manager's master
/// password, a login to save. The value goes straight into the answer: it is never shown again, kept or put in a notification.
struct InputCard: View, Equatable {
    let request: InputRequest
    let isAnswering: Bool
    /// The typed value; `""` skips.
    let onAnswer: (String) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.request == rhs.request && lhs.isAnswering == rhs.isAnswering }

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var value = ""
    @State private var identifier = ""

    private var isCompact: Bool { verticalSizeClass == .compact }

    private var canSend: Bool {
        let typed = !value.trimmingCharacters(in: .whitespaces).isEmpty
        return request.kind == .vaultSaveLogin ? typed && !identifier.trimmingCharacters(in: .whitespaces).isEmpty : typed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: isCompact ? Theme.Spacing.s : Theme.Spacing.m) {
            Label {
                Text(PromptCopy.title(of: request))
            } icon: {
                Circle().fill(Theme.needsInput).frame(width: 10, height: 10)
            }
            .font(.system(.subheadline, weight: .semibold))
            .foregroundStyle(Theme.ink)
            if let command = request.command, !command.isEmpty {
                Text(command)
                    .font(Font.meta(.footnote))
                    .foregroundStyle(CommandColors.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(CommandColors.block, in: RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous))
            }
            Text(explanation).font(.footnote).foregroundStyle(Theme.ink2)
            if request.kind == .vaultSaveLogin {
                field(TextField("Username or email", text: $identifier).textContentType(.username), id: "input.identifier")
            }
            field(valueField, id: "input.value")
            HStack(spacing: Theme.Spacing.s) {
                Button { onAnswer("") } label: { Text("Skip").frame(maxWidth: .infinity) }
                    .buttonStyle(CapsuleChoiceStyle(primary: false, compact: isCompact))
                    .accessibilityIdentifier("input.skip")
                Button { send() } label: { Text("Send").frame(maxWidth: .infinity) }
                    .buttonStyle(CapsuleChoiceStyle(primary: true, compact: isCompact))
                    .disabled(!canSend)
                    .accessibilityIdentifier("input.send")
            }
            .disabled(isAnswering)
            .opacity(isAnswering ? 0.6 : 1)
        }
        .padding(isCompact ? Theme.Spacing.m : Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CardChrome())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.input")
    }

    @ViewBuilder private var valueField: some View {
        switch request.kind {
        case .vaultCode:
            TextField("Code", text: $value).textContentType(.oneTimeCode)
        case .secret:
            SecureField(text: $value, prompt: Text(request.envVar ?? "Value").foregroundStyle(Theme.ink2)) {
                Text(request.envVar ?? "Value")
            }
        default:
            SecureField(text: $value, prompt: Text("Password").foregroundStyle(Theme.ink2)) { Text("Password") }
        }
    }

    private func field(_ content: some View, id: String) -> some View {
        content
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, Theme.Spacing.m)
            .frame(minHeight: isCompact ? 40 : 44)
            .background(Theme.ground, in: RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline) }
            .accessibilityIdentifier(id)
    }

    private var explanation: String {
        switch request.kind {
        case .secret:
            request.prompt ?? "Hermes asks for the value of \(request.envVar ?? "a setting"). It is stored on your computer, not in the chat."
        case .sudo:
            "The terminal tool needs your password to run this. It goes to Hermes only and is never shown in the chat."
        case .vaultCode:
            [request.subject.map { "The code for \($0)." }, request.prompt].compactMap { $0 }.joined(separator: " ")
        case .vaultUnlock:
            "The master password of \(request.subject ?? "your password manager"). Hermes keeps a session token, not the password."
        case .vaultSaveLogin:
            "Save the login for \(request.subject ?? "this site") in your password vault."
        }
    }

    private func send() {
        guard canSend else { return }
        if request.kind == .vaultSaveLogin {
            let login = ["identifier": identifier.trimmingCharacters(in: .whitespaces), "password": value]
            let data = (try? JSONSerialization.data(withJSONObject: login, options: [.sortedKeys])) ?? Data()
            onAnswer(String(data: data, encoding: .utf8) ?? "")
        } else {
            onAnswer(value)
        }
        value = ""
        identifier = ""
    }
}

/// Any other request: a picker or onboarding card only a Desktop draws, or a kind a newer gateway adds. It shows the
/// request's own words and lets the user answer in text (a kind the app knows nothing about) or skip, so the agent never
/// waits for a card that is not there.
struct OtherRequestCard: View, Equatable {
    let request: OtherRequest
    let isAnswering: Bool
    /// The typed answer, or `nil` to skip.
    let onAnswer: (String?) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.request == rhs.request && lhs.isAnswering == rhs.isAnswering }

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var typed = ""

    private var isCompact: Bool { verticalSizeClass == .compact }

    private var acceptsText: Bool { request.kind == .unknown }

    var body: some View {
        VStack(alignment: .leading, spacing: isCompact ? Theme.Spacing.s : Theme.Spacing.m) {
            Label {
                Text(PromptCopy.title(of: request))
            } icon: {
                Circle().fill(Theme.needsInput).frame(width: 10, height: 10)
            }
            .font(.system(.subheadline, weight: .semibold))
            .foregroundStyle(Theme.ink)
            if let text = request.text { Text(text).font(.system(.body, weight: .medium)) }
            Text(hint).font(.footnote).foregroundStyle(Theme.ink2)
            if acceptsText {
                TextField("Your answer", text: $typed, axis: .vertical)
                    .lineLimit(1...4)
                    .padding(.horizontal, Theme.Spacing.m)
                    .frame(minHeight: isCompact ? 40 : 44)
                    .background(Theme.ground, in: RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline) }
                    .accessibilityIdentifier("other.field")
            }
            HStack(spacing: Theme.Spacing.s) {
                Button { onAnswer(nil) } label: { Text("Skip").frame(maxWidth: .infinity) }
                    .buttonStyle(CapsuleChoiceStyle(primary: !acceptsText, compact: isCompact))
                    .accessibilityIdentifier("other.skip")
                if acceptsText {
                    Button { onAnswer(typed.trimmingCharacters(in: .whitespacesAndNewlines)) } label: {
                        Text("Answer").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(CapsuleChoiceStyle(primary: true, compact: isCompact))
                    .disabled(typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("other.answer")
                }
            }
            .disabled(isAnswering)
            .opacity(isAnswering ? 0.6 : 1)
        }
        .padding(isCompact ? Theme.Spacing.m : Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CardChrome())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.other")
    }

    private var hint: String {
        switch request.kind {
        case .themePick: "Choose the look in Hermes Desktop, or skip and Hermes carries on."
        case .setupBeat: "This step of the setup chat is answered in Hermes Desktop, or skip it here."
        case .unknown: "This app cannot show this kind of request yet. Answer in your own words, answer it in Hermes Desktop, or skip."
        }
    }
}
