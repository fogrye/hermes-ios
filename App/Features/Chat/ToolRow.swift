import HermesChat
import HermesCore
import HermesMarkdownUI
import SwiftUI

/// The formatted ARGUMENTS / RESULT of an expanded tool row, formatted once per value (a running tool re-renders
/// on every progress event, and pretty-printing a large result is not free).
private final class ToolPayloadMemo {
    private var arguments: (value: JSONValue?, text: String?)?
    private var result: (value: JSONValue?, text: String?)?

    func argumentsText(_ value: JSONValue?) -> String? {
        if let arguments, arguments.value == value { return arguments.text }
        let text = ChatFormat.payload(value)
        arguments = (value, text)
        return text
    }

    func resultText(_ value: JSONValue?) -> String? {
        if let result, result.value == value { return result.text }
        let text = ChatFormat.payload(value)
        result = (value, text)
        return text
    }
}

/// One tool call: glyph + "Ran echo hi" + duration; tap expands ARGUMENTS and RESULT.
struct ToolRow: View, Equatable {
    let tool: ToolActivity
    let isExpanded: Bool
    let onToggle: () -> Void
    /// Inside a group's card the row has none of its own.
    var carded = true
    /// The half of a shared reasoning + tools card this row draws.
    var join = CardJoin.none

    @State private var memo = ToolPayloadMemo()
    @ScaledMetric(relativeTo: .subheadline) private var glyphWidth: CGFloat = 18
    @Environment(\.chatFiles) private var chatFiles

    /// The files and folders this call names that the chat can open (empty where the dashboard cannot browse files).
    private var openable: [MarkdownFileTarget] {
        guard let chatFiles else { return [] }
        return ToolPresentation.files(of: tool).compactMap(chatFiles.target(for:))
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tool == rhs.tool && lhs.isExpanded == rhs.isExpanded && lhs.carded == rhs.carded
            && lhs.join == rhs.join
    }

    var body: some View {
        let description = ToolPresentation.describe(tool)
        let files = openable
        let arguments = isExpanded ? memo.argumentsText(tool.arguments) : nil
        let result = isExpanded ? memo.resultText(tool.result) : nil
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Button(action: onToggle) {
                HStack(spacing: Theme.Spacing.s) {
                    glyph(description)
                        .frame(width: glyphWidth)
                    Self.titleText(description.title)
                        .lineLimit(1)
                        .fadeMiddleTruncation()
                        .foregroundStyle(tool.status == .failed ? Theme.danger : Theme.ink2)
                        .shimmering(tool.status == .running)
                    Spacer(minLength: Theme.Spacing.s)
                    trailing
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.ink3)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .font(.subheadline)
                .frame(minHeight: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = description.title }
                ForEach(files, id: \.path) { target in
                    Button(Self.openTitle(target), systemImage: target.isFolder ? "folder" : "doc.text") {
                        chatFiles?.open(target, tool.id)
                    }
                }
                if tool.result != nil {
                    // Formatted on tap, in full (the on-screen section is clipped).
                    Button("Copy result", systemImage: "doc.on.clipboard") {
                        UIPasteboard.general.string = ChatFormat.fullPayload(tool.result)
                    }
                }
            }
            .accessibilityLabel(description.title)
            .accessibilityHint(isExpanded ? "Hides details" : "Shows arguments and result")
            .accessibilityIdentifier("chat.tool")

            if let answer = tool.answer {
                Label(answer.text, systemImage: answer.symbol)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.leading, glyphWidth + Theme.Spacing.s)
                    // The last line of a collapsed card: it needs the card's own bottom margin or it sits on the border.
                    .padding(.bottom, carded && !isExpanded ? Theme.Spacing.m : 0)
                    .accessibilityIdentifier("chat.tool.answer")
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    ForEach(files, id: \.path) { target in
                        Button { chatFiles?.open(target, tool.id) } label: {
                            Label(Self.openTitle(target), systemImage: target.isFolder ? "folder" : "doc.text")
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                                .fadeMiddleTruncation()
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.ink)
                        .accessibilityIdentifier("chat.tool.open")
                    }
                    if let detail = description.detail, arguments == nil, files.isEmpty {
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                    if let arguments { PayloadSection(title: "ARGUMENTS", text: arguments) }
                    if let result { PayloadSection(title: "RESULT", text: result) }
                    if arguments == nil, result == nil, tool.status != .running, description.detail == nil {
                        Text("No details").font(.caption).foregroundStyle(.tertiary)
                    }
                }
                .padding(.leading, glyphWidth + Theme.Spacing.s)
                .padding(.bottom, carded ? Theme.Spacing.m : 0)
                .disclosureTransition()
            }
        }
        .modifier(ToolCard(failed: tool.status == .failed, enabled: carded, join: join))
        .animation(.smooth(duration: 0.25), value: isExpanded)
    }

    /// "Ran" in sans, the command / tool name after it in mono.
    private static func titleText(_ title: String) -> Text {
        guard let space = title.firstIndex(of: " ") else { return Text(title).font(.subheadline) }
        let verb = title[..<space], rest = title[title.index(after: space)...]
        return Text("\(Text(verb + " ").font(.subheadline))\(Text(rest).font(Font.meta(.footnote)))")
    }

    /// "Open retry.py", "Open src/".
    nonisolated static func openTitle(_ target: MarkdownFileTarget) -> String {
        let name = FilePaths.name(of: target.path)
        return "Open \(name)" + (target.isFolder ? "/" : "")
    }

    @ViewBuilder
    private func glyph(_ description: ToolDescription) -> some View {
        switch tool.status {
        case .running:
            ProgressView().controlSize(.small).tint(Theme.working)
        case .failed:
            Image(systemName: "xmark").font(.footnote.weight(.bold)).foregroundStyle(Theme.danger)
        case .succeeded:
            Image(systemName: description.symbol).foregroundStyle(Theme.ink3)
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if tool.status == .running, let start = tool.startedAt {
            TimelineView(.periodic(from: start, by: 1)) { context in
                Text(ChatFormat.elapsed(context.date.timeIntervalSince(start)))
                    .monospacedDigit()
                    .font(Font.meta(.footnote))
                    .foregroundStyle(Theme.ink3)
            }
        } else if let duration = tool.duration {
            Text(ChatFormat.toolDuration(duration))
                .monospacedDigit()
                .font(Font.meta(.footnote))
                .foregroundStyle(Theme.ink3)
        }
    }
}

/// Monospaced block under an uppercase caption. Short text sits at its natural height; long text scrolls (max ≈240 pt).
/// `ViewThatFits` picks between the two, so no scroll view with a measured-after-the-fact height sits in the transcript.
struct PayloadSection: View {
    let title: String
    let text: String

    private static let maxHeight: CGFloat = 240

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
            ViewThatFits(in: .vertical) {
                payloadText
                ScrollView { payloadText }
            }
            .frame(maxHeight: Self.maxHeight)
            .background(Theme.fill, in: RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
        }
    }

    private var payloadText: some View {
        Text(text)
            .font(.system(.caption, design: .monospaced))
            .textSelection(.enabled)
            .padding(Theme.Spacing.s + 2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// More than two consecutive tool calls fold behind a one-line summary (a call waiting for its approval never joins the
/// fold, see `ChatRow`).
struct ToolGroupRow: View, Equatable {
    let rowID: String
    let tools: [ToolActivity]
    /// The expanded ids among the group's own id and its tools' ids.
    let expanded: Set<String>
    var join = CardJoin.none
    let onToggle: (String) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rowID == rhs.rowID && lhs.tools == rhs.tools && lhs.expanded == rhs.expanded && lhs.join == rhs.join
    }

    @ScaledMetric(relativeTo: .subheadline) private var glyphWidth: CGFloat = 18

    private var isExpanded: Bool { expanded.contains(rowID) }
    private var isRunning: Bool { tools.contains { $0.status == .running } }
    private var failedCount: Int { tools.count { $0.status == .failed } }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Button { onToggle(rowID) } label: {
                HStack(spacing: Theme.Spacing.s) {
                    Group {
                        if isRunning {
                            ProgressView().controlSize(.small).tint(Theme.working)
                        } else if failedCount > 0 {
                            Image(systemName: "xmark").font(.footnote.weight(.bold)).foregroundStyle(Theme.danger)
                        } else {
                            Image(systemName: "wrench.and.screwdriver").foregroundStyle(Theme.ink3)
                        }
                    }
                    .frame(width: glyphWidth)
                    Text(ToolPresentation.summarize(tools))
                        .fadeTruncation()
                        .lineLimit(2)
                        .font(.subheadline)
                        .foregroundStyle(Theme.ink2)
                        .shimmering(isRunning)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: Theme.Spacing.s)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.ink3)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .font(.subheadline)
                .frame(minHeight: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(ToolPresentation.summarize(tools))
            .accessibilityHint(isExpanded ? "Collapses the tool calls" : "Shows the tool calls")
            .accessibilityIdentifier("chat.toolgroup")

            if isExpanded {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    ForEach(tools) { tool in
                        ToolRow(tool: tool, isExpanded: expanded.contains(tool.id), onToggle: { onToggle(tool.id) }, carded: false)
                        .equatable()
                    }
                }
                .padding(.leading, glyphWidth + Theme.Spacing.s)
                .padding(.bottom, Theme.Spacing.m)
                .disclosureTransition()
            }
        }
        .modifier(ToolCard(failed: failedCount > 0 && !isRunning, join: join))
        .animation(.smooth(duration: 0.25), value: isExpanded)
    }
}

/// The card a tool row sits in: surface, hairline, 12 pt radius; a failed call has the red tint and its own border.
/// `join` draws one half of the card shared with the reasoning row above (top: no bottom edge, bottom: square top corners and
/// a 0.5 pt divider), so the two rows read as one card with no gap between them.
struct ToolCard: ViewModifier {
    let failed: Bool
    var enabled = true
    var join = CardJoin.none
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { card(content) } else { content }
    }

    private func card(_ content: Content) -> some View {
        let radius = Theme.Radius.medium
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: join == .bottom ? 0 : radius, bottomLeadingRadius: join == .top ? 0 : radius,
            bottomTrailingRadius: join == .top ? 0 : radius, topTrailingRadius: join == .bottom ? 0 : radius,
            style: .continuous
        )
        let line = failed ? Theme.danger.opacity(0.25) : Theme.hairline
        return content
            .padding(.horizontal, Theme.Spacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(failed ? Theme.danger.opacity(0.07) : Theme.surface, in: shape)
            .overlay {
                if join == .none {
                    shape.strokeBorder(line, lineWidth: 1)
                } else {
                    CardSides(radius: radius, top: join == .top).stroke(line, lineWidth: 1)
                }
            }
            .overlay(alignment: .top) {
                if join == .bottom { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
            }
    }
}

/// The border of a half card: both sides and the outer end with its two corners; the edge that meets the other half is open.
nonisolated private struct CardSides: Shape {
    let radius: CGFloat
    /// The top half (rounded top corners); else the bottom half.
    let top: Bool

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: 0.5, dy: 0.5)
        let sign: CGFloat = top ? 1 : -1
        // Walk from the open end up the left side, over the outer end, down the right side (mirrored for the bottom half).
        let outerY = top ? r.minY : r.maxY, openY = top ? r.maxY + 0.5 : r.minY - 0.5
        func arc(_ path: inout Path, x: CGFloat, from: Double, to: Double) {
            path.addArc(
                center: CGPoint(x: x, y: outerY + sign * radius), radius: radius,
                startAngle: .degrees(from), endAngle: .degrees(to), clockwise: !top
            )
        }
        var path = Path()
        path.move(to: CGPoint(x: r.minX, y: openY))
        path.addLine(to: CGPoint(x: r.minX, y: outerY + sign * radius))
        arc(&path, x: r.minX + radius, from: 180, to: top ? 270 : 90)
        path.addLine(to: CGPoint(x: r.maxX - radius, y: outerY))
        arc(&path, x: r.maxX - radius, from: top ? 270 : 90, to: 0)
        path.addLine(to: CGPoint(x: r.maxX, y: openY))
        return path
    }
}
