import HermesChat
import SwiftUI

/// Inline error (with Retry), "Stopped" and info notes.
struct NoticeRow: View, Equatable {
    let notice: TranscriptNotice
    /// Retry is offered only on the newest error.
    let canRetry: Bool
    let onRetry: () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.notice == rhs.notice && lhs.canRetry == rhs.canRetry
    }

    var body: some View {
        switch notice.kind {
        case .error:
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                Label {
                    Text(notice.message).textSelection(.enabled)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                }
                .font(.subheadline)
                if canRetry {
                    Button("Retry", systemImage: "arrow.clockwise", action: onRetry)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(.red)
                        .accessibilityIdentifier("chat.error.retry")
                }
            }
            .padding(Theme.Spacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.errorTint, in: RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("chat.notice.error")
        case .interrupted:
            Label(notice.message, systemImage: "stop.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .accessibilityIdentifier("chat.notice.interrupted")
        case .info:
            Text(notice.message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }
}

/// Shimmering status ("Thinking" / "Running terminal…") with the working indicator before it and a live turn timer, shown
/// while a turn runs and nothing else moves. The indicator sits in a slot as wide as its widest frame, so the text after
/// it never shifts as the frames change.
struct StatusLine: View {
    let text: String
    let startedAt: Date?
    var indicator: WorkingIndicatorStyle = .off

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            WorkingIndicatorGlyph(style: indicator)
            ShimmerText(text)
                .fadeTruncation()
                .lineLimit(1)
            if let startedAt {
                TimelineView(.periodic(from: startedAt, by: 1)) { context in
                    Text(ChatFormat.elapsed(context.date.timeIntervalSince(startedAt)))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
        .accessibilityIdentifier("chat.status")
    }
}

/// One-line trace of an answered approval / clarify card.
struct AnsweredNote: View, Equatable {
    let note: AnsweredRequest

    var body: some View {
        Label(note.text, systemImage: note.symbol)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("chat.request.answered")
    }
}
