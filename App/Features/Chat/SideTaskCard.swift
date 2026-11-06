import HermesChat
import HermesCore
import SwiftUI

/// A side question (`/btw`) or a background task (`/bg`) beside the conversation: its own tinted card with the prompt, a
/// progress or result state and a dismiss button, never part of the assistant's turn.
struct SideTaskCard: View, Equatable {
    let task: SideTask
    let onDismiss: () -> Void
    let onRetry: () -> Void
    let onSelectText: (SelectableText) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.task == rhs.task
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            header
            Text(task.prompt)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(task.kind == .aside ? .primary : .secondary)
                .lineLimit(task.kind == .aside ? 4 : 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("chat.side.prompt")
            content
        }
        .padding(Theme.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Self.tint(of: task.kind).opacity(0.10), in: Self.shape)
        .overlay(Self.shape.strokeBorder(Self.tint(of: task.kind).opacity(0.35), lineWidth: 1))
        .padding(.leading, Theme.Spacing.m)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(task.kind == .aside ? "chat.side.aside" : "chat.side.background")
    }

    private static let shape = RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous)

    nonisolated static func tint(of kind: SideTaskKind) -> Color {
        kind == .aside ? .indigo : .teal
    }

    nonisolated static func title(of kind: SideTaskKind) -> String {
        kind == .aside ? "Aside" : "Background task"
    }

    nonisolated static func symbol(of kind: SideTaskKind) -> String {
        kind == .aside ? "bubble.left.and.text.bubble.right" : "moon.zzz"
    }

    private var header: some View {
        HStack(spacing: Theme.Spacing.s) {
            Label(Self.title(of: task.kind), systemImage: Self.symbol(of: task.kind))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Self.tint(of: task.kind))
            statusBadge
            Spacer(minLength: 0)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(task.isRunning ? "Stop waiting" : "Dismiss")
            .accessibilityIdentifier("chat.side.dismiss")
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch task.status {
        case .running:
            ProgressView().controlSize(.mini)
        case .done:
            Image(systemName: "checkmark.circle.fill").font(.footnote).foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.orange)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch task.status {
        case .running:
            Text(task.kind == .aside ? "Thinking about it…" : "Working in the background. The result lands here.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("chat.side.running")
        case .done:
            let answer = task.text.isEmpty ? "(no answer)" : task.text
            MarkdownText(text: answer)
                .equatable()
                .contentShape(.rect)
                .messageMenu(text: answer, title: Self.title(of: task.kind), actions: [], select: onSelectText)
                .accessibilityIdentifier("chat.side.answer")
        case let .failed(reason):
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                Text(reason)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("chat.side.error")
                Button("Try Again", action: onRetry)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("chat.side.retry")
            }
        }
    }
}
