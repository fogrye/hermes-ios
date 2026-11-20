import HermesCore
import SwiftUI

/// "<Agent> wants to run" — warning-tinted card with the command and the offered choices.
struct ApprovalCard: View, Equatable {
    let request: ApprovalRequest
    let isAnswering: Bool
    /// "<Agent> wants to run" (Hermes for the default agent).
    var title = Self.defaultTitle
    let onAnswer: (ApprovalChoice) -> Void

    nonisolated static let defaultTitle = "Hermes wants to run"

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// The other answers ("Allow for session", "Always allow") are folded away until the chevron opens the card.
    @State private var expanded: Bool

    init(
        request: ApprovalRequest,
        isAnswering: Bool,
        title: String = Self.defaultTitle,
        startsExpanded: Bool = false,
        onAnswer: @escaping (ApprovalChoice) -> Void
    ) {
        self.request = request
        self.isAnswering = isAnswering
        self.title = title
        self.onAnswer = onAnswer
        _expanded = State(initialValue: startsExpanded)
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.request == rhs.request && lhs.isAnswering == rhs.isAnswering && lhs.title == rhs.title
    }

    private var choices: [ApprovalChoice] {
        let offered = request.choices.isEmpty ? ApprovalChoice.allCases : request.choices
        return ApprovalChoice.allCases.filter(offered.contains)
    }

    /// A phone on its side has about 250 pt for the transcript above the composer: the card is as short as it can be, its
    /// choices in one row (a column of four full-size buttons is 200 pt by itself), so the answer is always in view.
    private var isCompact: Bool { verticalSizeClass == .compact }

    /// A plugin's `approve` directive reaches the app as a synthetic command "<tool> (plugin approval rule)" with no
    /// `tool_name`: the tag names that tool and the card has no command block (the description says what is asked).
    private var pluginTool: String? {
        let suffix = "> (plugin approval rule)"
        guard request.toolName?.isEmpty != false, request.command.hasPrefix("<"), request.command.hasSuffix(suffix)
        else { return nil }
        return String(request.command.dropFirst().dropLast(suffix.count))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: isCompact ? Theme.Spacing.s : Theme.Spacing.m) {
            HStack(spacing: Theme.Spacing.s) {
                Label {
                    Text(title)
                } icon: {
                    Circle().fill(Theme.needsInput).frame(width: 10, height: 10)
                }
                .font(.system(.subheadline, weight: .semibold))
                .foregroundStyle(Theme.ink)
                Spacer(minLength: 0)
                // Dangerous-command approvals carry `command` and no `tool_name`: they come from the terminal tool.
                if let tool = pluginTool ?? request.toolName.flatMap({ $0.isEmpty ? nil : $0 })
                    ?? (request.command.isEmpty ? nil : "terminal") {
                    Text(tool).font(Font.meta(.caption)).foregroundStyle(Theme.ink3).lineLimit(1)
                }
            }
            if !request.command.isEmpty, pluginTool == nil {
                Text(request.command)
                    .font(Font.meta(.footnote))
                    .foregroundStyle(CommandColors.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(CommandColors.block, in: RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous))
            }
            if !request.description.isEmpty {
                Text(request.description).font(.footnote).foregroundStyle(Theme.ink2)
            }
            choiceButtons
                .disabled(isAnswering)
                .opacity(isAnswering ? 0.6 : 1)
        }
        .padding(isCompact ? Theme.Spacing.m : Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CardChrome())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.approval")
    }

    /// Deny and Allow Once as two equal capsules in one row (Allow Once on the trailing side), the other answers behind a
    /// "More options" disclosure that expands the card in place. Nothing the server offers is dropped.
    @ViewBuilder private var choiceButtons: some View {
        VStack(spacing: isCompact ? Theme.Spacing.xs : Theme.Spacing.s) {
            HStack(spacing: Theme.Spacing.s) {
                ForEach([ApprovalChoice.deny, .once].filter(choices.contains), id: \.self) { choice in
                    Button { onAnswer(choice) } label: {
                        Text(Self.title(of: choice)).lineLimit(2).multilineTextAlignment(.center).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(CapsuleChoiceStyle(primary: choice == .once, compact: isCompact))
                    .accessibilityIdentifier("approval.\(choice.rawValue)")
                }
            }
            let more = [ApprovalChoice.session, .always].filter(choices.contains)
            if !more.isEmpty {
                Button {
                    withAnimation(.snappy(duration: 0.25)) { expanded.toggle() }
                } label: {
                    Label("More options", systemImage: "chevron.down")
                        .labelStyle(MoreOptionsLabelStyle(expanded: expanded))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.signalInk)
                        .frame(minHeight: isCompact ? 24 : 32)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                .accessibilityHint(expanded ? "Hides the other answers" : "Shows the other answers")
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("approval.more")
                if expanded {
                    HStack(spacing: Theme.Spacing.s) {
                        ForEach(more, id: \.self) { choice in
                            Button { onAnswer(choice) } label: {
                                Text(Self.title(of: choice)).lineLimit(2).multilineTextAlignment(.center).frame(maxWidth: .infinity)
                            }
                            .buttonStyle(CapsuleChoiceStyle(primary: false, compact: isCompact))
                            .accessibilityIdentifier("approval.\(choice.rawValue)")
                        }
                    }
                    .transition(.opacity)
                }
            }
        }
    }

    nonisolated static func title(of choice: ApprovalChoice) -> String {
        switch choice {
        case .once: "Allow Once"
        case .session: "Allow for session"
        case .always: "Always allow"
        case .deny: "Deny"
        }
    }
}

/// Questions with single/multi-select choices or a free-text field; Submit / Skip.
struct ClarifyCard: View, Equatable {
    let request: ClarifyRequest
    let isAnswering: Bool
    /// "Hermes has a question", or the agent's name for a chat of another agent.
    var title = Self.defaultTitle
    let onAnswer: ([String: String]?) -> Void

    nonisolated static let defaultTitle = "Hermes has a question"

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.request == rhs.request && lhs.isAnswering == rhs.isAnswering
    }

    @State private var selected: [String: Set<String>] = [:]
    @State private var typed: [String: String] = [:]
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// A phone on its side has about 250 pt for the transcript above the composer: a card of a question and its choices in a
    /// column is taller than that and its header ends up under the navigation bar. Here the choices share a row when they fit,
    /// and everything is a little tighter, so the question and the way to answer it stand whole above the composer.
    private var isCompact: Bool { verticalSizeClass == .compact }

    var body: some View {
        VStack(alignment: .leading, spacing: isCompact ? Theme.Spacing.s : Theme.Spacing.l) {
            Label {
                Text(title)
            } icon: {
                Circle().fill(Theme.needsInput).frame(width: 10, height: 10)
            }
            .font(.system(.subheadline, weight: .semibold))
            .foregroundStyle(Theme.ink)
            ForEach(request.questions) { question in
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    Text(question.question).font(.system(.body, weight: .medium))
                    if !question.choices.isEmpty { choices(of: question) }
                    // Choices and a field of the reader's own words, together (the server takes a typed answer either way). On a
                    // phone on its side the field is left out beside choices (no room for it above the keyboard): the composer
                    // below takes the words ("Or answer in your own words").
                    if question.choices.isEmpty || !isCompact {
                        TextField("Your answer", text: binding(for: question.id), axis: .vertical)
                            .lineLimit(1...4)
                            .padding(.horizontal, Theme.Spacing.m)
                            .frame(minHeight: isCompact ? 40 : 44)
                            .background(Theme.ground, in: RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous))
                            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline) }
                    }
                }
            }
            HStack(spacing: Theme.Spacing.s) {
                Button { onAnswer(nil) } label: { Text("Skip").frame(maxWidth: .infinity) }
                    .buttonStyle(CapsuleChoiceStyle(primary: false, compact: isCompact))
                    .accessibilityIdentifier("clarify.skip")
                Button { onAnswer(answers) } label: { Text("Submit").frame(maxWidth: .infinity) }
                    .buttonStyle(CapsuleChoiceStyle(primary: true, compact: isCompact))
                    .disabled(answers.isEmpty)
                    .accessibilityIdentifier("clarify.submit")
            }
            .disabled(isAnswering)
        }
        .padding(isCompact ? Theme.Spacing.m : Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CardChrome())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.clarify")
    }

    /// The choices of a question: a column; on a phone on its side one row when the choices fit side by side, the column when
    /// they do not.
    @ViewBuilder private func choices(of question: ClarifyQuestion) -> some View {
        if isCompact {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Theme.Spacing.s) {
                    ForEach(question.choices, id: \.self) { choiceButton(question, $0) }
                }
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    ForEach(question.choices, id: \.self) { choiceButton(question, $0) }
                }
            }
        } else {
            ForEach(question.choices, id: \.self) { choice in
                choiceButton(question, choice)
            }
        }
    }

    private func binding(for id: String) -> Binding<String> {
        Binding(get: { typed[id, default: ""] }, set: {
            typed[id] = $0
            if !$0.isEmpty { selected[id] = [] }
        })
    }

    private func choiceButton(_ question: ClarifyQuestion, _ choice: String) -> some View {
        let isSelected = selected[question.id, default: []].contains(choice)
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return Button {
            toggle(choice, in: question)
        } label: {
            HStack(spacing: Theme.Spacing.m) {
                Image(systemName: Self.symbol(selected: isSelected, multi: question.multiSelect))
                    .foregroundStyle(isSelected ? Theme.ink : Theme.ink3)
                Text(choice).font(.subheadline).foregroundStyle(Theme.ink).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.vertical, isCompact ? Theme.Spacing.s : 10)
            .frame(minHeight: isCompact ? 40 : 48)
            .background(isSelected ? Theme.fill : Color.clear, in: shape)
            .overlay(shape.strokeBorder(isSelected ? Theme.ink : Theme.hairline, lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    nonisolated static func symbol(selected: Bool, multi: Bool) -> String {
        switch (selected, multi) {
        case (true, true): "checkmark.square.fill"
        case (true, false): "largecircle.fill.circle"
        case (false, true): "square"
        case (false, false): "circle"
        }
    }

    private func toggle(_ choice: String, in question: ClarifyQuestion) {
        typed[question.id] = ""
        if question.multiSelect {
            if !selected[question.id, default: []].insert(choice).inserted { selected[question.id]?.remove(choice) }
        } else {
            selected[question.id] = [choice]
        }
    }

    /// Question id → answer; unanswered questions are omitted. Multi-select answers join with ", " in choice order.
    private var answers: [String: String] {
        var result: [String: String] = [:]
        for question in request.questions {
            let text = typed[question.id, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
            let picked = question.choices.filter { selected[question.id, default: []].contains($0) }
            if !text.isEmpty {
                result[question.id] = text
            } else if !picked.isEmpty {
                result[question.id] = picked.joined(separator: ", ")
            }
        }
        return result
    }
}

/// The card chrome of the approval and clarify cards: surface, hairline border, 20 pt radius, soft shadow.
private struct CardChrome: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        content
            .background(Theme.surface, in: shape)
            .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.07), radius: 16, y: 6)
    }
}

/// Capsule answer button, at least 44 pt tall: the primary one is the amber signal with a dark label, the rest are quiet fills.
private struct CapsuleChoiceStyle: ButtonStyle {
    let primary: Bool
    let compact: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .padding(.horizontal, Theme.Spacing.l)
            .frame(minHeight: 44)
            .background(primary ? Theme.signal : Theme.fill, in: Capsule())
            .modifier(LabelColor(primary: primary))
            .opacity(configuration.isPressed ? 0.7 : (isEnabled ? 1 : 0.4))
            .contentShape(Capsule())
    }
}

private struct LabelColor: ViewModifier {
    let primary: Bool
    func body(content: Content) -> some View {
        if primary { content.onAccentLabel() } else { content.foregroundStyle(Theme.ink) }
    }
}

/// The dark mono block behind a command (Theme has no token for it): #111113 / #1C1C1F with #F2F2F3 text.
private enum CommandColors {
    static let text = Color(red: 0xF2 / 255, green: 0xF2 / 255, blue: 0xF3 / 255)
    static var block: Color { Color(uiColor: blockUI) }
    nonisolated private static var blockUI: UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0x1C / 255, green: 0x1C / 255, blue: 0x1F / 255, alpha: 1)
                : UIColor(red: 0x11 / 255, green: 0x11 / 255, blue: 0x13 / 255, alpha: 1)
        }
    }
}

/// "More options ⌄": the text first, the chevron after it, turned up while the card is open.
private struct MoreOptionsLabelStyle: LabelStyle {
    let expanded: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.title
            configuration.icon.font(.caption2.weight(.semibold)).rotationEffect(.degrees(expanded ? 180 : 0))
        }
    }
}
