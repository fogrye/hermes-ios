import HermesChat
import SwiftUI

/// "Thinking" (live timer, shimmer, capped auto-following preview) → "Thought for 12s" (collapsed by default).
struct ReasoningRow: View, Equatable {
    let block: ReasoningBlock
    let isExpanded: Bool
    /// The top half of the card it shares with the tool row below.
    var join = CardJoin.none
    let onToggle: () -> Void

    /// Height of the live preview (about six lines of the small reasoning type).
    private static let previewHeight: CGFloat = 112

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.block == rhs.block && lhs.isExpanded == rhs.isExpanded && lhs.join == rhs.join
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
                .frame(minHeight: 40)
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
                .padding(.bottom, Theme.Spacing.m)
                // The live preview leaves when the reasoning ends, not by a tap: the answer below takes its place at
                // once (a row animates its own content, not the rows around it), so it must not fade out under it.
                .disclosureTransition(animatesRemoval: !(block.isStreaming && !isExpanded))
            }
        }
        .modifier(ToolCard(failed: false, join: join))
        .animation(.smooth(duration: 0.25), value: showsBody)
    }

    /// "Thinking 0:12" turns into "Thought for 12s" at once: the two labels have different widths, and cross-fading
    /// them draws both on top of each other for a few frames.
    @ViewBuilder
    private var title: some View {
        Group {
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
        .transaction(value: block.isStreaming) { $0.animation = nil }
    }

    /// About six lines pinned to the newest text. The text lays out at its full height and the frame clips it from the
    /// top, so there is no nested scroll view whose height would have to settle while the row streams.
    private var preview: some View {
        MarkdownText(text: block.text, style: .reasoning, isStreaming: true)
            .equatable()
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxHeight: Self.previewHeight, alignment: .bottom)
            .clipped()
            .mask {
                LinearGradient(
                    stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.25)],
                    startPoint: .top, endPoint: .bottom
                )
            }
    }
}
