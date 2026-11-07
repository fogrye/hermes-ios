import HermesCore
import SwiftUI

/// One group chat in the Bots tab: the members' faces, name, newest message, time and what it waits on.
struct RoomRowView: View {
    var row: RoomsViewModel.Row
    var resolver: RoomMemberResolver
    var now: Date
    var formatter = RelativeTimeFormatter()

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var faceSize: CGFloat = 26

    private var isLargeText: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        Group {
            if isLargeText {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    faces
                    details
                    status
                }
            } else {
                HStack(alignment: .center, spacing: Theme.Spacing.m) {
                    faces
                    details
                    Spacer(minLength: 0)
                    status
                }
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("room.row.\(row.room.roomID)")
    }

    /// Up to three overlapping faces, then "+n".
    private var faces: some View {
        let shown = Array(row.room.members.prefix(3))
        return HStack(spacing: -faceSize * 0.35) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, member in
                MemberAvatar(member: member, resolver: resolver, size: faceSize)
                    .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 2))
                    .zIndex(Double(shown.count - index))
            }
            if row.room.members.count > shown.count {
                Text("+\(row.room.members.count - shown.count)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, faceSize * 0.45)
            }
        }
        .frame(minWidth: faceSize * 2)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
            HStack(spacing: Theme.Spacing.s) {
                Text(row.room.name).font(.body.weight(.semibold)).lineLimit(isLargeText ? 3 : 1)
                Text("\(row.memberCount) bots").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            if let preview = row.preview {
                Text(preview)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(isLargeText ? 4 : 2)
                    .accessibilityIdentifier("room.preview")
            } else {
                Text("No messages yet").font(.subheadline).foregroundStyle(.tertiary)
            }
        }
    }

    private var status: some View {
        VStack(alignment: isLargeText ? .leading : .trailing, spacing: Theme.Spacing.xs) {
            if let date = row.lastActivity {
                Text(formatter.string(for: date, now: now)).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            }
            if row.needsYou {
                HStack(spacing: Theme.Spacing.xs) {
                    StatusDot(color: Theme.needsInput, size: 7)
                    Text("Needs you").font(.caption2).foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("room.needsYou")
            } else if row.working {
                HStack(spacing: Theme.Spacing.xs) {
                    StatusDot(color: Theme.working, pulsing: true, size: 7)
                    Text("Working").font(.caption2).foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("room.working")
            }
        }
    }
}
