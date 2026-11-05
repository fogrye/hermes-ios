import HermesCore
import SwiftUI

/// "Approval needed" — warning-tinted card with the command and the offered choices.
struct ApprovalCard: View, Equatable {
    let request: ApprovalRequest
    let isAnswering: Bool
    let onAnswer: (ApprovalChoice) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.request == rhs.request && lhs.isAnswering == rhs.isAnswering
    }

    private var choices: [ApprovalChoice] {
        let offered = request.choices.isEmpty ? ApprovalChoice.allCases : request.choices
        return ApprovalChoice.allCases.filter(offered.contains)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Label("Approval needed", systemImage: "exclamationmark.shield.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            if !request.description.isEmpty {
                Text(request.description).font(.subheadline)
            }
            if !request.command.isEmpty {
                Text(request.command)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(Theme.Spacing.m - 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
            }
            VStack(spacing: Theme.Spacing.s) {
                ForEach(choices, id: \.self) { choice in
                    Button { onAnswer(choice) } label: {
                        Text(Self.title(of: choice)).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: Theme.Radius.small + 2))
                    .controlSize(.large)
                    .tint(choice == .deny ? .red : (choice == .once ? .accentColor : .secondary))
                    .accessibilityIdentifier("approval.\(choice.rawValue)")
                }
            }
            .disabled(isAnswering)
            .opacity(isAnswering ? 0.6 : 1)
        }
        .padding(Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.warningTint, in: RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.approval")
    }

    nonisolated static func title(of choice: ApprovalChoice) -> String {
        switch choice {
        case .once: "Allow once"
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
    let onAnswer: ([String: String]?) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.request == rhs.request && lhs.isAnswering == rhs.isAnswering
    }

    @State private var selected: [String: Set<String>] = [:]
    @State private var typed: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            Label("Hermes has a question", systemImage: "questionmark.bubble.fill")
                .font(.headline)
                .foregroundStyle(.tint)
            ForEach(request.questions) { question in
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    Text(question.question).font(.subheadline.weight(.medium))
                    if question.choices.isEmpty {
                        TextField("Your answer", text: binding(for: question.id), axis: .vertical)
                            .textFieldStyle(.roundedBorder)
                            .lineLimit(1...4)
                    } else {
                        ForEach(question.choices, id: \.self) { choice in
                            choiceButton(question, choice)
                        }
                    }
                }
            }
            HStack(spacing: Theme.Spacing.s) {
                Button("Skip") { onAnswer(nil) }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("clarify.skip")
                Button("Submit") { onAnswer(answers) }
                    .buttonStyle(.borderedProminent)
                    .disabled(answers.isEmpty)
                    .accessibilityIdentifier("clarify.submit")
            }
            .controlSize(.large)
            .disabled(isAnswering)
        }
        .padding(Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.clarify")
    }

    private func binding(for id: String) -> Binding<String> {
        Binding(get: { typed[id, default: ""] }, set: { typed[id] = $0 })
    }

    private func choiceButton(_ question: ClarifyQuestion, _ choice: String) -> some View {
        let isSelected = selected[question.id, default: []].contains(choice)
        return Button {
            toggle(choice, in: question)
        } label: {
            HStack {
                Image(systemName: Self.symbol(selected: isSelected, multi: question.multiSelect))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                Text(choice).foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .padding(Theme.Spacing.m - 2)
            .background(
                .quaternary.opacity(isSelected ? 0.9 : 0.5),
                in: RoundedRectangle(cornerRadius: Theme.Radius.small + 2, style: .continuous)
            )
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
            if question.choices.isEmpty {
                let text = typed[question.id, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { result[question.id] = text }
            } else {
                let picked = question.choices.filter { selected[question.id, default: []].contains($0) }
                if !picked.isEmpty { result[question.id] = picked.joined(separator: ", ") }
            }
        }
        return result
    }
}
