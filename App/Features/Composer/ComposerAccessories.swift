import HermesChat
import HermesCore
import SwiftUI

/// What the composer's extra controls ask the chat to do.
struct ComposerActions {
    var send: () -> Void
    var stop: () -> Void
    /// A send mid-turn by an explicit route (the send button's menu).
    var sendVia: (BusyRoute) -> Void
    var cancelEdit: () -> Void
    var editQueued: (QueuedMessage.ID) -> Void
    var deleteQueued: (QueuedMessage.ID) -> Void
    var steerQueued: (QueuedMessage.ID) -> Void
    var resumeQueue: () -> Void
}

// MARK: - Suggestions

/// The native suggestion list above the composer: slash commands and skills, their arguments, `@` references.
struct SuggestionList: View {
    let items: [ComposerSuggestion]
    let onPick: (ComposerSuggestion) -> Void

    private static let maxHeight: CGFloat = 264

    private var groups: [(title: String, items: [ComposerSuggestion])] {
        var result: [(String, [ComposerSuggestion])] = []
        for item in items {
            if let index = result.firstIndex(where: { $0.0 == item.group }) {
                result[index].1.append(item)
            } else {
                result.append((item.group, [item]))
            }
        }
        return result
    }

    var body: some View {
        let groups = groups
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(groups, id: \.title) { group in
                    if groups.count > 1 {
                        Text(group.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                            .padding(.horizontal, Theme.Spacing.l)
                            .padding(.top, Theme.Spacing.s)
                            .padding(.bottom, Theme.Spacing.xs)
                    }
                    ForEach(group.items) { item in
                        SuggestionRow(item: item) { onPick(item) }
                    }
                }
            }
            .padding(.vertical, Theme.Spacing.xs)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: Self.maxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Suggestions")
        .accessibilityIdentifier("composer.suggestions")
    }
}

private struct SuggestionRow: View {
    let item: ComposerSuggestion
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.m) {
                Image(systemName: Self.symbol(for: item.kind))
                    .font(.footnote)
                    .foregroundStyle(item.kind == .skill ? Color.accentColor : .secondary)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Theme.Spacing.s) {
                        Text(item.title)
                            .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if let hint = item.usageHint {
                            Text(hint)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    if !item.summary.isEmpty {
                        Text(item.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, Theme.Spacing.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.summary.isEmpty ? item.title : "\(item.title), \(item.summary)")
        .accessibilityIdentifier("composer.suggestion.\(item.title)")
    }

    static func symbol(for kind: ComposerSuggestion.Kind) -> String {
        switch kind {
        case .command: "slash.circle"
        case .skill: "sparkles"
        case .option: "arrow.turn.down.right"
        case .file: "doc"
        case .folder: "folder"
        case .reference: "at"
        }
    }
}

// MARK: - Queue

/// Messages held back while a turn runs: "N Queued", each with Steer now / Edit / Delete (Desktop's queue panel).
struct QueueStrip: View {
    let controls: ChatControlState
    let isTurnRunning: Bool
    let actions: ComposerActions

    private static let visibleRows = 3

    var body: some View {
        let queue = controls.queue
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack(spacing: Theme.Spacing.s) {
                Label(
                    controls.isQueuePaused ? "\(queue.count) Queued — paused" : "\(queue.count) Queued",
                    systemImage: "clock"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("composer.queue.title")
                Spacer(minLength: 0)
                if controls.isQueuePaused {
                    Button("Resume", action: actions.resumeQueue)
                        .font(.caption.weight(.semibold))
                        .accessibilityIdentifier("composer.queue.resume")
                }
            }
            ForEach(queue.prefix(Self.visibleRows)) { message in
                QueueRow(message: message, canSteer: isTurnRunning && message.attachments.isEmpty, actions: actions)
            }
            if queue.count > Self.visibleRows {
                Text("+\(queue.count - Self.visibleRows) more")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.queue")
    }
}

private struct QueueRow: View {
    let message: QueuedMessage
    let canSteer: Bool
    let actions: ComposerActions

    private var label: String {
        if !message.text.isEmpty { return message.text }
        return message.attachments.isEmpty ? "Empty turn" : "Attachment-only turn"
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Text(label)
                .font(.subheadline)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !message.attachments.isEmpty {
                Label("\(message.attachments.count)", systemImage: "paperclip")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .labelStyle(.titleAndIcon)
            }
            if canSteer {
                iconButton("arrow.turn.down.right", "Steer — redirect the live turn now", id: "steer") { actions.steerQueued(message.id) }
            }
            iconButton("pencil", "Edit queued message", id: "edit") { actions.editQueued(message.id) }
            iconButton("xmark.circle.fill", "Delete queued message", id: "delete") { actions.deleteQueued(message.id) }
        }
    }

    private func iconButton(_ symbol: String, _ label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier("composer.queue.\(id)")
    }
}

// MARK: - Editing

/// "Editing message" above the field while a sent message is being rewritten.
struct EditingBanner: View {
    let target: EditTarget
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Image(systemName: "pencil")
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 0) {
                Text("Editing message").font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button(action: onCancel) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel editing")
            .accessibilityIdentifier("composer.edit.cancel")
        }
        .padding(.leading, Theme.Spacing.m)
        .padding(.trailing, Theme.Spacing.xs)
        .padding(.vertical, Theme.Spacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.edit")
    }

    private var detail: String {
        let kept = target.keptAttachments.count
        let base = "Sending replaces it and everything after it"
        guard kept > 0 else { return base }
        return base + " · keeps \(kept) attachment\(kept == 1 ? "" : "s")"
    }
}

/// What a send does right now, as one line under the field while a turn runs.
struct BusyHint: View {
    let mode: BusyInputMode
    let hasAttachments: Bool

    var body: some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.Spacing.xs)
            .accessibilityIdentifier("composer.busyHint")
    }

    var text: String {
        if hasAttachments { return "Queued for the next turn" }
        switch mode {
        case .interrupt: return "Stops the reply and redirects it"
        case .steer: return "Steers after the next tool call"
        case .queue: return "Queued for the next turn"
        }
    }
}
