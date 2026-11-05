import HermesChat
import SwiftUI

/// One tool call: glyph + "Ran echo hi" + duration; tap expands ARGUMENTS and RESULT.
struct ToolRow: View, Equatable {
    let tool: ToolActivity
    let isExpanded: Bool
    let onToggle: () -> Void

    nonisolated static func == (lhs: ToolRow, rhs: ToolRow) -> Bool {
        lhs.tool == rhs.tool && lhs.isExpanded == rhs.isExpanded
    }

    var body: some View {
        let description = ToolPresentation.describe(tool)
        let arguments = isExpanded ? ChatFormat.payload(tool.arguments) : nil
        let result = isExpanded ? ChatFormat.payload(tool.result) : nil
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Button(action: onToggle) {
                HStack(spacing: Theme.Spacing.s) {
                    glyph(description)
                        .frame(width: 18)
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
            .accessibilityLabel(description.title)
            .accessibilityHint(isExpanded ? "Hides details" : "Shows arguments and result")
            .accessibilityIdentifier("chat.tool")

            if isExpanded {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    if let detail = description.detail, arguments == nil {
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                    if let arguments { PayloadSection(title: "ARGUMENTS", text: arguments) }
                    if let result { PayloadSection(title: "RESULT", text: result) }
                    if arguments == nil, result == nil, tool.status != .running, description.detail == nil {
                        Text("No details").font(.caption).foregroundStyle(.tertiary)
                    }
                }
                .padding(.leading, 18 + Theme.Spacing.s)
                .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
        .animation(.smooth(duration: 0.25), value: isExpanded)
    }

    @ViewBuilder
    private func glyph(_ description: ToolDescription) -> some View {
        switch tool.status {
        case .running:
            ProgressView().controlSize(.small)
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

/// Monospaced, scrollable block (max ≈240 pt) under an uppercase caption.
struct PayloadSection: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
            ScrollView([.vertical, .horizontal]) {
                Text(text)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(Theme.Spacing.s + 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 240)
            .fixedSize(horizontal: false, vertical: true)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
        }
    }
}

/// More than two consecutive tool calls fold behind a one-line summary.
struct ToolGroupRow: View, Equatable {
    let rowID: String
    let tools: [ToolActivity]
    let isExpanded: Bool
    let onToggle: () -> Void
    let isToolExpanded: (String) -> Bool
    let onToggleTool: (String) -> Void

    nonisolated static func == (lhs: ToolGroupRow, rhs: ToolGroupRow) -> Bool {
        lhs.rowID == rhs.rowID && lhs.tools == rhs.tools && lhs.isExpanded == rhs.isExpanded
    }

    private var isRunning: Bool { tools.contains { $0.status == .running } }
    private var failedCount: Int { tools.filter { $0.status == .failed }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Button(action: onToggle) {
                HStack(spacing: Theme.Spacing.s) {
                    Group {
                        if isRunning {
                            ProgressView().controlSize(.small)
                        } else if failedCount > 0 {
                            Image(systemName: "exclamationmark.circle").foregroundStyle(.red)
                        } else {
                            Image(systemName: "wrench.and.screwdriver").foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 18)
                    Text(ToolPresentation.summarize(tools))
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
                        ToolRow(tool: tool, isExpanded: isToolExpanded(tool.id), onToggle: { onToggleTool(tool.id) })
                            .equatable()
                    }
                }
                .padding(.leading, 18 + Theme.Spacing.s)
                .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
        .animation(.smooth(duration: 0.25), value: isExpanded)
    }
}
