import HermesChat
import SwiftUI

/// "Thinking" (live timer, shimmer, capped auto-following preview) → "Thought for 12s" (collapsed by default).
struct ReasoningRow: View, Equatable {
    let block: ReasoningBlock
    let isExpanded: Bool
    let onToggle: () -> Void

    nonisolated static func == (lhs: ReasoningRow, rhs: ReasoningRow) -> Bool {
        lhs.block == rhs.block && lhs.isExpanded == rhs.isExpanded
    }

    private var showsPreview: Bool { block.isStreaming && !isExpanded }
    private var showsBody: Bool { isExpanded || block.isStreaming }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Button(action: onToggle) {
                HStack(spacing: Theme.Spacing.s) {
                    Image(systemName: "brain")
                        .font(.footnote)
                        .symbolEffect(.pulse, isActive: block.isStreaming)
                    title
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(ChatFormat.reasoningTitle(isStreaming: block.isStreaming, duration: block.duration))
            .accessibilityHint(isExpanded ? "Collapses the reasoning" : "Expands the reasoning")
            .accessibilityIdentifier("chat.reasoning.toggle")

            if showsBody, !block.text.isEmpty {
                Group {
                    if showsPreview {
                        preview
                    } else {
                        MarkdownText(text: block.text, style: .reasoning, isStreaming: block.isStreaming).equatable()
                    }
                }
                .padding(.leading, Theme.Spacing.l + Theme.Spacing.xs)
                .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
        .animation(.smooth(duration: 0.25), value: showsPreview)
        .animation(.smooth(duration: 0.25), value: showsBody)
    }

    @ViewBuilder
    private var title: some View {
        if block.isStreaming {
            ShimmerText("Thinking")
            if let start = block.startedAt {
                TimelineView(.periodic(from: start, by: 1)) { context in
                    Text(ChatFormat.elapsed(context.date.timeIntervalSince(start)))
                        .monospacedDigit()
                        .font(.footnote)
                }
            }
        } else {
            Text(ChatFormat.reasoningTitle(isStreaming: false, duration: block.duration))
        }
    }

    /// About six lines, pinned to the newest text.
    private var preview: some View {
        ScrollView {
            MarkdownText(text: block.text, style: .reasoning, isStreaming: block.isStreaming).equatable()
        }
        .defaultScrollAnchor(.bottom)
        .scrollDisabled(true)
        .frame(maxHeight: 112)
        .mask {
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.25)], startPoint: .top, endPoint: .bottom)
        }
    }
}
