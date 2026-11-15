import HermesCore
import SwiftUI

/// The session's standing goal as a capsule under the navigation bar: status, turns used and the goal's text. Tap opens the sheet.
struct GoalPill: View {
    let goal: SessionGoal
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 7) {
                Image(systemName: Self.symbol(of: goal)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.working)
                Text("Goal · \(Text(goal.title).fontWeight(.semibold))")
                    .font(.system(.footnote, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .fadeTruncation()
                    .lineLimit(1)
                Text(Self.progress(of: goal)).font(Font.meta(.caption2)).foregroundStyle(Theme.working)
            }
            .padding(.leading, 10)
            .padding(.trailing, Theme.Spacing.m)
            .frame(minHeight: 32)
            .background(Theme.fill, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.top, Theme.Spacing.s)
        .padding(.bottom, Theme.Spacing.xs)
        .accessibilityLabel("Goal, \(Self.statusWord(of: goal)): \(goal.title)")
        .accessibilityHint("Shows the goal")
        .accessibilityIdentifier("chat.goal.pill")
    }

    nonisolated static func symbol(of goal: SessionGoal) -> String {
        switch goal.status {
        case .active: goal.isParked ? "hourglass" : "target"
        case .paused: "pause.circle"
        case .done: "checkmark.circle.fill"
        case .other: "target"
        }
    }

    static func tint(of goal: SessionGoal) -> Color {
        switch goal.status {
        case .active: Theme.ink
        case .paused: Theme.ink2
        case .done: Theme.ink
        case .other: Theme.ink2
        }
    }

    nonisolated static func statusWord(of goal: SessionGoal) -> String {
        switch goal.status {
        case .active: goal.isParked ? "waiting" : "active"
        case .paused: "paused"
        case .done: "done"
        case let .other(word): word
        }
    }

    nonisolated static func progress(of goal: SessionGoal) -> String {
        "turn \(goal.turnsUsed)"
    }
}

/// View, set, pause, resume and clear the goal (`/goal`).
struct GoalSheet: View {
    let model: ChatViewModel

    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var isConfirmingClear = false

    var body: some View {
        NavigationStack {
            Form {
                if let goal = model.controls.goal {
                    goalSections(goal)
                } else {
                    newGoalSection
                }
            }
            .navigationTitle("Goal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .confirmationDialog("Clear the goal?", isPresented: $isConfirmingClear, titleVisibility: .visible) {
                Button("Clear Goal", role: .destructive) { Task { await model.performGoal(.clear) } }
            } message: {
                Text("Hermes stops working toward it.")
            }
        }
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("chat.goal.sheet")
    }

    private var newGoalSection: some View {
        Section {
            TextField("What should Hermes work toward?", text: $draft, axis: .vertical)
                .lineLimit(2...6)
                .accessibilityIdentifier("chat.goal.field")
            Button("Set Goal") {
                let text = draft
                draft = ""
                Task { await model.setGoal(text) }
            }
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("chat.goal.set")
        } header: {
            Text("No goal")
        } footer: {
            Text("A goal keeps Hermes working across turns until a judge decides it is achieved, or its turn budget runs out.")
        }
    }

    @ViewBuilder
    private func goalSections(_ goal: SessionGoal) -> some View {
        Section {
            Label(goal.title, systemImage: GoalPill.symbol(of: goal))
                .foregroundStyle(.primary)
                .accessibilityIdentifier("chat.goal.title")
            LabeledContent("Status", value: GoalPill.statusWord(of: goal).capitalized)
            LabeledContent("Turns", value: goal.maxTurns > 0 ? "\(goal.turnsUsed)/\(goal.maxTurns)" : "\(goal.turnsUsed)")
            if let reason = goal.pausedReason { LabeledContent("Paused", value: reason) }
            if let wait = goal.waitReason { LabeledContent("Waiting on", value: wait) }
        }
        if goal.lastVerdict != nil || goal.lastReason != nil {
            Section("Last check") {
                if let verdict = goal.lastVerdict { LabeledContent("Verdict", value: verdict.capitalized) }
                if let reason = goal.lastReason { Text(reason).font(.footnote) }
            }
        }
        if !goal.subgoals.isEmpty {
            Section("Also required") {
                ForEach(Array(goal.subgoals.enumerated()), id: \.offset) { Text($0.element) }
            }
        }
        if !goal.gateCommands.isEmpty {
            Section("Quality gates") {
                ForEach(goal.gateCommands, id: \.self) { Text($0).font(.system(.footnote, design: .monospaced)) }
            }
        }
        Section {
            switch goal.status {
            case .active:
                Button("Pause Goal", systemImage: "pause") { Task { await model.performGoal(.pause) } }
                    .accessibilityIdentifier("chat.goal.pause")
            case .paused:
                Button("Resume Goal", systemImage: "play") { Task { await model.performGoal(.resume) } }
                    .accessibilityIdentifier("chat.goal.resume")
            case .done, .other:
                EmptyView()
            }
            Button("Clear Goal", systemImage: "xmark.circle", role: .destructive) { isConfirmingClear = true }
                .accessibilityIdentifier("chat.goal.clear")
        }
    }
}
