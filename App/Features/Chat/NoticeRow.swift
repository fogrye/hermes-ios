import HermesChat
import SwiftUI

/// Inline error (with Retry) and info notes.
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
            HStack(spacing: Theme.Spacing.m) {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.danger)
                    .frame(width: 32, height: 32)
                    .background(Theme.errorTint, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("Turn stopped")
                        .font(.system(.subheadline, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Text(notice.message)
                        .font(.footnote)
                        .foregroundStyle(Theme.ink2)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if canRetry {
                    Button(action: onRetry) {
                        Text("Retry")
                            .font(.system(.subheadline, weight: .semibold))
                            .foregroundStyle(Theme.ground)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 36)
                            .background(Theme.ink, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("chat.error.retry")
                }
            }
            .padding(.vertical, Theme.Spacing.m)
            .padding(.leading, 14)
            .padding(.trailing, Theme.Spacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("chat.notice.error")
        case .info:
            Text(notice.message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }
}

/// "Response stopped", the small line under a reply whose turn was stopped (Desktop's, as small and as quiet): left-aligned with
/// the reply's text, one line, never a divider between messages.
struct StoppedNote: View {
    var body: some View {
        Label("Response stopped", systemImage: "stop.circle")
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("chat.reply.stopped")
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
                        .foregroundStyle(Theme.ink3)
                }
            }
        }
        .font(.subheadline)
        .foregroundStyle(Theme.ink2)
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
