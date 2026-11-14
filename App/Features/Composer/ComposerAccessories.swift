import HermesChat
import HermesCore
import SwiftUI

/// What the composer's extra controls ask the chat to do.
struct ComposerActions {
    var send: () -> Void
    /// "Add to queue" while a turn runs.
    var queue: () -> Void
    var stop: () -> Void
    var cancelEdit: () -> Void
    var editQueued: (QueuedMessage.ID) -> Void
    var deleteQueued: (QueuedMessage.ID) -> Void
    var sendQueuedNow: (QueuedMessage.ID) -> Void
    var resumeQueue: () -> Void
    /// Stops waiting for a running side task (its card goes, a late result is dropped).
    var dismissSide: (String) -> Void
    /// The text of the newest message this chat sent (Up in an empty composer brings it back).
    var lastSentText: () -> String? = { nil }
}

// MARK: - Suggestions

/// The native suggestion list above the composer: slash commands and skills, their arguments, `@` references.
struct SuggestionList: View {
    let items: [ComposerSuggestion]
    /// The row the arrow keys are on; Tab and Return take it.
    var highlighted: ComposerSuggestion.ID?
    /// The height the chat leaves for this list between the navigation bar and the field (nil where it is not measured).
    var room: CGFloat?
    let onPick: (ComposerSuggestion) -> Void

    private static let maxHeight: CGFloat = 264
    /// A phone on its side: the list shares the height above the keyboard with the transcript and the field (four of its
    /// one-line rows, as far as the room goes).
    private static let compactMaxHeight: CGFloat = 120
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// On its side the list covers the transcript, up to the top of the window: what the chat has above the keyboard (the
    /// navigation bar is out of the way while the reader types, `HidesBarWhileTyping`), less the field and its padding.
    private var maxListHeight: CGFloat {
        guard verticalSizeClass == .compact else { return Self.maxHeight }
        guard let room else { return Self.compactMaxHeight }
        return min(Self.compactMaxHeight, max(40, room))
    }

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
        let compact = verticalSizeClass == .compact
        ScrollViewReader { proxy in
            RowsHeight(maxHeight: maxListHeight, rowCount: compact ? items.count : nil, inset: Theme.Spacing.xs) {
                ScrollView {
                    // Not lazy: the layout above needs the whole content's height, and a list is at most a few dozen rows.
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(groups, id: \.title) { group in
                            if groups.count > 1, !compact {
                                Text(group.title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .textCase(.uppercase)
                                    .padding(.horizontal, Theme.Spacing.l)
                                    .padding(.top, Theme.Spacing.s)
                                    .padding(.bottom, Theme.Spacing.xs)
                            }
                            ForEach(group.items) { item in
                                SuggestionRow(item: item, isHighlighted: item.id == highlighted, isCompact: compact) { onPick(item) }
                                    .id(item.id)
                            }
                        }
                    }
                    .padding(.vertical, Theme.Spacing.xs)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .onChange(of: highlighted) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
        .clipShape(.rect(cornerRadius: 22, style: .continuous))
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Suggestions")
        .accessibilityIdentifier("composer.suggestions")
    }
}

/// The suggestion list with the room the chat has for it: what the screen measured (`screen`) less the glass block with the
/// field (`fieldBlock`) and its gaps. Both are read here, in the list's own body, so the keyboard moving the one and the field
/// growing the other re-evaluate only an open list, not the composer or the chat.
struct MeasuredSuggestionList: View {
    let items: [ComposerSuggestion]
    var highlighted: ComposerSuggestion.ID?
    let screen: MeasuredHeight?
    let fieldBlock: MeasuredHeight
    let onPick: (ComposerSuggestion) -> Void

    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// Only a phone on its side (compact height) sizes the list by the room; upright it is capped at its own height.
    private var room: CGFloat? {
        guard verticalSizeClass == .compact, let height = screen?.value else { return nil }
        return height - (fieldBlock.value ?? 0) - Theme.Spacing.s - Theme.Spacing.xs
    }

    var body: some View {
        SuggestionList(items: items, highlighted: highlighted, room: room, onPick: onPick)
    }
}

/// Sizes its one child, a scroll view of rows, to its content up to `maxHeight`, and when the rows are all of one height
/// (`rowCount`, a phone on its side) to a whole number of them: the scroll view fills exactly what it is given, so a row cut
/// by the list's edge cannot be drawn beyond it, and no row shows half. `inset` is the padding above and below the rows.
private struct RowsHeight: Layout {
    var maxHeight: CGFloat
    var rowCount: Int?
    var inset: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let content = child.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        var height = min(content.height, maxHeight)
        if content.height > maxHeight, let rowCount, rowCount > 0 {
            let row = (content.height - 2 * inset) / CGFloat(rowCount)
            let fitting = max(1, ((maxHeight - 2 * inset) / row).rounded(.down))
            height = fitting * row + 2 * inset
        }
        return CGSize(width: proposal.width ?? content.width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

private struct SuggestionRow: View {
    let item: ComposerSuggestion
    var isHighlighted = false
    /// A phone on its side: one line per row so a few fit between the navigation bar and the field.
    var isCompact = false
    let action: () -> Void

    /// Regular height: the name and its usage hint above the description (two lines of it). On its side: all of it in one
    /// line when it fits, else the name and the description alone (a hint cut in the middle of a word says nothing).
    @ViewBuilder private var texts: some View {
        if isCompact {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                    titleLine(showsHint: true)
                    summary
                }
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                    titleLine(showsHint: false)
                    summary
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 2) {
                titleLine(showsHint: true)
                summary
            }
        }
    }

    private func titleLine(showsHint: Bool) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            Text(item.title)
                .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                .foregroundStyle(.primary)
                .fadeTruncation()
                .lineLimit(1)
                .layoutPriority(1)
            if showsHint, let hint = item.usageHint {
                Text(hint)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .fadeTruncation()
                    .lineLimit(1)
                    .layoutPriority(1)
            }
        }
    }

    @ViewBuilder private var summary: some View {
        if !item.summary.isEmpty {
            Text(item.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fadeTruncation()
                .lineLimit(isCompact ? 1 : 2)
                .multilineTextAlignment(.leading)
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.m) {
                Image(systemName: Self.symbol(for: item.kind))
                    .font(.footnote)
                    .foregroundStyle(item.kind == .skill ? Color.accentColor : .secondary)
                    .frame(width: 20)
                texts
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, isCompact ? Theme.Spacing.xs : Theme.Spacing.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .background(isHighlighted ? Color.accentColor.opacity(0.18) : .clear)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.summary.isEmpty ? item.title : "\(item.title), \(item.summary)")
        .accessibilityIdentifier("composer.suggestion.\(item.title)")
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
    }

    static func symbol(for kind: ComposerSuggestion.Kind) -> String {
        switch kind {
        case .command: "command"
        case .skill: "sparkles"
        case .option: "arrow.turn.down.right"
        case .file: "doc"
        case .folder: "folder"
        case .reference: "at"
        case .agent: "person.crop.circle"
        }
    }
}

// MARK: - Queue

/// Messages held back while a turn runs: "N Queued", each with Send now / Edit / Delete (Desktop's queue panel).
struct QueueStrip: View {
    let controls: ChatControlState
    let isTurnRunning: Bool
    let actions: ComposerActions
    /// The full list (the title and every row), for the popover that stands in for the strip: no glass of its own and the
    /// regular-height layout wherever the window is.
    var listsAll = false

    private static let visibleRows = 3
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        let queue = controls.queue
        let isCompact = verticalSizeClass == .compact && !listsAll
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            if isCompact {
                // A phone on its side: one line (the count, then the first message), so the strip never outgrows the room
                // the keyboard leaves above the field.
                HStack(spacing: Theme.Spacing.s) {
                    titleLabel(queue.count, short: true)
                    if let first = queue.first {
                        QueueRow(
                            message: first, canSendNow: !isTurnRunning || first.attachments.isEmpty, actions: actions
                        )
                    } else {
                        Spacer(minLength: 0)
                    }
                    if controls.isQueuePaused { resumeButton }
                }
            } else {
                HStack(spacing: Theme.Spacing.s) {
                    titleLabel(queue.count, short: false)
                    Spacer(minLength: 0)
                    if controls.isQueuePaused { resumeButton }
                }
                ForEach(queue.prefix(Self.visibleRows)) { message in
                    QueueRow(
                        message: message, canSendNow: !isTurnRunning || message.attachments.isEmpty, actions: actions
                    )
                }
                if queue.count > Self.visibleRows {
                    Text("+\(queue.count - Self.visibleRows) more")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, isCompact ? Theme.Spacing.xs : Theme.Spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(StripBackground(isShown: !listsAll))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.queue")
    }

    private func titleLabel(_ count: Int, short: Bool) -> some View {
        Label(
            short ? "\(count)" : (controls.isQueuePaused ? "\(count) Queued — paused" : "\(count) Queued"),
            systemImage: "clock"
        )
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .accessibilityLabel(controls.isQueuePaused ? "\(count) Queued — paused" : "\(count) Queued")
        .accessibilityIdentifier("composer.queue.title")
    }

    private var resumeButton: some View {
        Button("Resume", action: actions.resumeQueue)
            .font(.caption.weight(.semibold))
            .accessibilityIdentifier("composer.queue.resume")
    }
}

/// The queue strip's glass, left out where the list stands in a popover (which has a surface of its own).
private struct StripBackground: ViewModifier {
    let isShown: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isShown {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        } else {
            content
        }
    }
}

private struct QueueRow: View {
    let message: QueuedMessage
    let canSendNow: Bool
    let actions: ComposerActions

    private var label: String {
        if !message.text.isEmpty { return message.text }
        return message.attachments.isEmpty ? "Empty turn" : "Attachment-only turn"
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Text(label)
                .font(.subheadline)
                .fadeTruncation()
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !message.attachments.isEmpty {
                Label("\(message.attachments.count)", systemImage: "paperclip")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .labelStyle(.titleAndIcon)
            }
            if canSendNow {
                iconButton("paperplane", "Send now", id: "sendNow") { actions.sendQueuedNow(message.id) }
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

// MARK: - Side tasks

/// Side tasks that still run (Ask Aside, Run in Background), above the field; the result lands in the chat as a card.
struct SideTaskStrip: View {
    let tasks: [SideTask]
    let onStopWaiting: (String) -> Void

    var body: some View {
        VStack(spacing: Theme.Spacing.xs) {
            ForEach(tasks) { task in
                HStack(spacing: Theme.Spacing.s) {
                    ProgressView().controlSize(.mini).tint(Theme.working)
                    Image(systemName: task.kind.symbol).font(.caption).foregroundStyle(task.kind.tint)
                    Text(task.prompt)
                        .font(.footnote)
                        .fadeTruncation()
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button { onStopWaiting(task.id) } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop waiting for \(task.prompt)")
                    .accessibilityIdentifier("composer.side.stop")
                }
                .padding(.horizontal, Theme.Spacing.m)
                .frame(minHeight: 36)
                .background(.regularMaterial, in: Capsule())
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("composer.side.task")
            }
        }
    }
}

private extension SideTaskKind {
    var symbol: String {
        switch self {
        case .aside: "bubble.left.and.text.bubble.right"
        case .background: "moon.zzz"
        }
    }

    var tint: Color {
        switch self {
        case .aside: .indigo
        case .background: .teal
        }
    }
}
