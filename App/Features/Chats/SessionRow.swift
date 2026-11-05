import HermesCore
import SwiftUI

/// One row of the chat list: status gutter, title + preview, age.
struct SessionRow: View, Equatable {
    var session: SessionSummary
    var now: Date
    var formatter = RelativeTimeFormatter()

    /// Equal when what is drawn is equal: the session and its age text (`now` itself changes every tick).
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.session == rhs.session && lhs.age == rhs.age
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var dotSize = 8
    @ScaledMetric(relativeTo: .body) private var gutterWidth = 14
    @ScaledMetric(relativeTo: .body) private var gutterHeight = 22

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.s) {
            gutter
            if dynamicTypeSize.isAccessibilitySize {
                // Large text: stack everything so titles wrap instead of truncating to a few letters.
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    titleLine(lineLimit: 3)
                    previewLine(lineLimit: 2)
                    ageLine
                }
            } else {
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    titleLine(lineLimit: 1)
                    previewLine(lineLimit: 1)
                }
                Spacer(minLength: Theme.Spacing.s)
                ageLine
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private func titleLine(lineLimit: Int) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            Text(session.displayTitle)
                .font(.body.weight(session.unread ? .semibold : .regular))
                .foregroundStyle(session.title == nil ? .secondary : .primary)
                .lineLimit(lineLimit)
            if let profile = profileName {
                Text(profile)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, Theme.Spacing.s - 1)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: .capsule)
                    .lineLimit(1)
            }
        }
    }

    private func previewLine(lineLimit: Int) -> some View {
        Text(previewText)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(lineLimit)
    }

    @ViewBuilder private var ageLine: some View {
        if let age {
            Text(age)
                .font(.footnote)
                .foregroundStyle(session.unread ? Color.accentColor : .secondary)
                .monospacedDigit()
        }
    }

    /// Running sessions pulse, unread ones get a dot, pinned ones a pin; otherwise the gutter stays empty so titles align.
    private var gutter: some View {
        ZStack {
            if session.isActive {
                StatusDot(pulsing: true, size: dotSize)
            } else if session.unread {
                StatusDot(size: dotSize)
            } else if session.pinned {
                Image(systemName: "pin.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(35))
            }
        }
        .frame(width: gutterWidth, height: gutterHeight)
    }

    private var profileName: String? {
        guard !session.isDefaultProfile, let profile = session.profile, !profile.isEmpty else { return nil }
        return profile
    }

    private var previewText: String {
        let text = (session.preview ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? " " : text
    }

    nonisolated private var age: String? {
        DateGrouping.activityDate(session).map { formatter.string(for: $0, now: now) }
    }

    private var accessibilityText: String {
        var parts = [session.displayTitle]
        if session.isActive { parts.append("Running") }
        if session.unread { parts.append("Unread") }
        if session.pinned { parts.append("Pinned") }
        if let preview = session.preview, !preview.isEmpty { parts.append(preview) }
        if let age { parts.append(age) }
        return parts.joined(separator: ", ")
    }
}

#Preview {
    List {
        SessionRow(
            session: SessionSummary(id: "1", title: "List two fruits", preview: "Apple and banana.", unread: true, isActive: true,
                                    lastActive: Date().addingTimeInterval(-300)),
            now: .now
        )
        SessionRow(
            session: SessionSummary(id: "2", title: nil, preview: "", profile: "research", isDefaultProfile: false,
                                    lastActive: Date().addingTimeInterval(-90_000)),
            now: .now
        )
    }
}
