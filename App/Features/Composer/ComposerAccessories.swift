import HermesChat
import HermesCore
import SwiftUI

/// What the composer's extra controls ask the chat to do.
struct ComposerActions {
    var send: () -> Void
    /// "Add to Queue" (long press on Send) while a turn runs.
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

/// The suggestion list in the composer's own glass block, above the field: slash commands and skills, their arguments, `@`
/// references. It draws no glass of its own.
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
    /// `fieldBlock` is the field's part of the glass block (the list is inside the block now); what the block adds around
    /// it is its vertical padding (two `xxs` on its side), the gap between list and field, and the bottom padding.
    private var room: CGFloat? {
        guard verticalSizeClass == .compact, let height = screen?.value else { return nil }
        return height - (fieldBlock.value ?? 0) - 2 * Theme.Spacing.xxs - Theme.Spacing.s - 0.5 - Theme.Spacing.xs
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
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.m) {
                Text(item.title)
                    .font(.system(.footnote, design: .monospaced, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .fadeTruncation()
                    .lineLimit(1)
                    .frame(minWidth: 74, alignment: .leading)
                    .layoutPriority(1)
                summary
            }
        }
    }

    private func titleLine(showsHint: Bool) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            Text(item.title)
                .font(Font.meta(.subheadline).weight(.semibold))
                .foregroundStyle(Theme.ink)
                .fadeTruncation()
                .lineLimit(1)
                .layoutPriority(1)
            if showsHint, let hint = item.usageHint {
                Text(hint)
                    .font(Font.meta(.caption))
                    .foregroundStyle(Theme.ink3)
                    .fadeTruncation()
                    .lineLimit(1)
                    .layoutPriority(1)
            }
        }
    }

    @ViewBuilder private var summary: some View {
        if !item.summary.isEmpty {
            Text(item.summary)
                .font(.footnote)
                .foregroundStyle(Theme.ink2)
                .fadeTruncation()
                .lineLimit(1)
                .multilineTextAlignment(.leading)
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.m) {
                if item.kind != .command {
                    Image(systemName: Self.symbol(for: item.kind))
                        .font(.footnote)
                        .foregroundStyle(Theme.ink3)
                        .frame(width: 20)
                }
                texts
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: isCompact ? nil : 38)
            .padding(.vertical, isCompact ? Theme.Spacing.xs : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .background(isHighlighted ? Theme.ink.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, Theme.Spacing.xs)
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
    /// The composer's glass container: the strip's glass morphs out of / into the composer's through it.
    var glassNamespace: Namespace.ID?

    private static let visibleRows = 3
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        let queue = controls.queue
        let isCompact = verticalSizeClass == .compact && !listsAll
        VStack(alignment: .leading, spacing: isCompact ? Theme.Spacing.xs : 0) {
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
                    if controls.isQueuePaused {
                        resumeButton
                    } else {
                        Text("sent in order when the turn ends")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(Theme.ink3)
                            .fadeTruncation()
                            .lineLimit(1)
                    }
                }
                .frame(minHeight: 30)
                .padding(.horizontal, Theme.Spacing.s)
                ForEach(Array(queue.prefix(Self.visibleRows).enumerated()), id: \.element.id) { index, message in
                    Divider().overlay(Theme.ink.opacity(0.08))
                    QueueRow(
                        message: message, number: index + 1,
                        canSendNow: !isTurnRunning || message.attachments.isEmpty, actions: actions
                    )
                }
                if queue.count > Self.visibleRows {
                    Text("+\(queue.count - Self.visibleRows) more")
                        .font(.caption)
                        .foregroundStyle(Theme.ink3)
                        .padding(.horizontal, Theme.Spacing.s)
                }
            }
        }
        .padding(.horizontal, isCompact ? Theme.Spacing.m : 6)
        .padding(.vertical, isCompact ? Theme.Spacing.xs : 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(StripBackground(isShown: !listsAll, namespace: glassNamespace))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.queue")
    }

    @ViewBuilder
    private func titleLabel(_ count: Int, short: Bool) -> some View {
        let text = controls.isQueuePaused ? "\(count) Queued — paused" : "\(count) Queued"
        Group {
            if short {
                Label("\(count)", systemImage: "clock")
            } else {
                Text(text)
            }
        }
        .font(.system(.footnote, weight: .semibold))
        .foregroundStyle(Theme.ink)
        .accessibilityLabel(text)
        .accessibilityIdentifier("composer.queue.title")
    }

    private var resumeButton: some View {
        Button(action: actions.resumeQueue) {
            // A 44 pt target around the 14 pt caption: the padding that makes it is taken back outside it, so the strip's own
            // size and the caption's place do not change.
            Text("Resume")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 15)
                .contentShape(.rect)
        }
        .padding(.horizontal, -12)
        .padding(.vertical, -15)
        .accessibilityIdentifier("composer.queue.resume")
    }
}

/// The queue strip's glass, left out where the list stands in a popover (which has a surface of its own).
private struct StripBackground: ViewModifier {
    let isShown: Bool
    var namespace: Namespace.ID?

    @ViewBuilder
    func body(content: Content) -> some View {
        if isShown {
            if let namespace {
                content
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .glassEffectID("composer.queue", in: namespace)
            } else {
                content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
        } else {
            content
        }
    }
}

private struct QueueRow: View {
    let message: QueuedMessage
    /// The row's place in the queue (1-based); nil in the one-line layout on its side.
    var number: Int?
    let canSendNow: Bool
    let actions: ComposerActions

    private var label: String {
        if !message.text.isEmpty { return message.text }
        return message.attachments.isEmpty ? "Empty turn" : "Attachment-only turn"
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            if let number {
                Text("\(number)")
                    .font(.system(.caption2, design: .monospaced, weight: .medium))
                    .foregroundStyle(Theme.ink3)
            }
            Text(label)
                .font(.subheadline)
                .foregroundStyle(Theme.ink)
                .fadeTruncation()
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !message.attachments.isEmpty {
                Label("\(message.attachments.count)", systemImage: "paperclip")
                    .font(.caption)
                    .foregroundStyle(Theme.ink2)
                    .labelStyle(.titleAndIcon)
            }
            if canSendNow {
                Button { actions.sendQueuedNow(message.id) } label: {
                    Text("Send now")
                        .font(.system(.caption, weight: .semibold))
                        .foregroundStyle(Theme.ground)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 30)
                        .background(Theme.ink, in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Send now")
                .accessibilityIdentifier("composer.queue.sendNow")
            }
            Menu {
                Button("Edit", systemImage: "pencil") { actions.editQueued(message.id) }
                    .accessibilityIdentifier("composer.queue.edit")
                Button("Delete", systemImage: "trash", role: .destructive) { actions.deleteQueued(message.id) }
                    .accessibilityIdentifier("composer.queue.delete")
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .frame(width: 30, height: 30)
                    .background(Theme.ink.opacity(0.06), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .accessibilityLabel("More for this queued message")
            .accessibilityIdentifier("composer.queue.more")
        }
        .padding(.leading, number == nil ? 0 : Theme.Spacing.s)
        .padding(.trailing, number == nil ? 0 : Theme.Spacing.xs)
        .frame(height: number == nil ? nil : 46)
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
                .foregroundStyle(Theme.ink)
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
                    Image(systemName: task.kind.symbol).font(.caption).foregroundStyle(Theme.ink2)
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
        case .aside: Theme.ink2
        case .background: Theme.ink2
        }
    }
}
