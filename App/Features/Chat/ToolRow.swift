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

    @State private var memo = ToolPayloadMemo()
    @ScaledMetric(relativeTo: .subheadline) private var glyphWidth: CGFloat = 18
    @Environment(\.chatFiles) private var chatFiles

    /// The files and folders this call names that the chat can open (empty where the dashboard cannot browse files).
    private var openable: [MarkdownFileTarget] {
        guard let chatFiles else { return [] }
        return ToolPresentation.files(of: tool).compactMap(chatFiles.target(for:))
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tool == rhs.tool && lhs.isExpanded == rhs.isExpanded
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
                    Text(description.title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(tool.status == .failed ? Color.red : Color.secondary)
                        .shimmering(tool.status == .running)
                    Spacer(minLength: Theme.Spacing.s)
                    trailing
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .font(.subheadline)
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
                    .accessibilityIdentifier("chat.tool.answer")
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    ForEach(files, id: \.path) { target in
                        Button { chatFiles?.open(target, tool.id) } label: {
                            Label(Self.openTitle(target), systemImage: target.isFolder ? "folder" : "doc.text")
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tint)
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
                .disclosureTransition()
            }
        }
        .animation(.smooth(duration: 0.25), value: isExpanded)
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
            Image(systemName: "exclamationmark.circle").foregroundStyle(.red)
        case .succeeded:
            Image(systemName: description.symbol).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if tool.status == .running, let start = tool.startedAt {
            TimelineView(.periodic(from: start, by: 1)) { context in
                Text(ChatFormat.elapsed(context.date.timeIntervalSince(start)))
                    .monospacedDigit()
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }
        } else if let duration = tool.duration {
            Text(ChatFormat.toolDuration(duration))
                .monospacedDigit()
                .font(.footnote)
                .foregroundStyle(.tertiary)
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
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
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
    let onToggle: (String) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rowID == rhs.rowID && lhs.tools == rhs.tools && lhs.expanded == rhs.expanded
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
                            Image(systemName: "exclamationmark.circle").foregroundStyle(.red)
                        } else {
                            Image(systemName: "wrench.and.screwdriver").foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: glyphWidth)
                    Text(ToolPresentation.summarize(tools))
                        .fadeTruncation()
                        .lineLimit(2)
                        .foregroundStyle(.secondary)
                        .shimmering(isRunning)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: Theme.Spacing.s)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .font(.subheadline)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(ToolPresentation.summarize(tools))
            .accessibilityHint(isExpanded ? "Collapses the tool calls" : "Shows the tool calls")
            .accessibilityIdentifier("chat.toolgroup")

            if isExpanded {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    ForEach(tools) { tool in
                        ToolRow(tool: tool, isExpanded: expanded.contains(tool.id), onToggle: { onToggle(tool.id) })
                        .equatable()
                    }
                }
                .padding(.leading, glyphWidth + Theme.Spacing.s)
                .disclosureTransition()
            }
        }
        .animation(.smooth(duration: 0.25), value: isExpanded)
    }
}
