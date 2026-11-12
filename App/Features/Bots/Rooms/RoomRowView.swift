import HermesCore
import SwiftUI

/// The line counts that decide a group chat row's height, kept while the row is on screen (`RowShapes`).
struct RoomRowShape: Equatable {
    /// Lines of the newest message (or of the placeholder of an empty room).
    var preview = 1
}

/// One group chat in the Bots tab: the members' faces, name, newest message, time and what it waits on.
struct RoomRowView: View {
    var row: RoomsViewModel.Row
    @Environment(\.listWidth) private var listWidth
    var resolver: RoomMemberResolver
    var now: Date
    var formatter = RelativeTimeFormatter()

    /// Keeps the row's line counts while it is on screen, so a message that arrives late changes text, not height.
    /// Without one the row is laid out for what it holds. Not part of what the row shows (a reference).
    var shapes: RowShapes<String, RoomRowShape>?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var faceSize: CGFloat = 26

    private var isLargeText: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        let shape = shape
        return Group {
            if isLargeText {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    faces
                    details(shape)
                    status
                }
            } else {
                HStack(alignment: .center, spacing: Theme.Spacing.m) {
                    faces
                    details(shape)
                    Spacer(minLength: 0)
                    status
                }
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("room.row.\(row.room.roomID)")
        .onAppear { shapes?.appeared(row.id, size: dynamicTypeSize) }
        .onDisappear { shapes?.disappeared(row.id, size: dynamicTypeSize) }
    }

    /// Up to three overlapping faces, then "+n", in a slot of one width so every row's text starts at the same x.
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
        .frame(width: Self.slotWidth(faceSize: faceSize), alignment: .leading)
    }

    /// Three faces and the "+n" fit; the Bots list starts its dividers after it.
    static func slotWidth(faceSize: CGFloat) -> CGFloat { faceSize * 3 }

    /// The row's line counts: the ones it is pinned to while on screen, else those of what it holds now.
    private var shape: RoomRowShape {
        guard let shapes else { return idealShape }
        return shapes.shape(for: row.id, size: dynamicTypeSize) { idealShape }
    }

    /// The lines the preview needs for what is known now (the placeholder of an empty room takes one).
    private var idealShape: RoomRowShape {
        guard let preview = row.preview else { return RoomRowShape(preview: 1) }
        // The text column is what is left beside the faces and the time / status column.
        _ = listWidth
        let beside = isLargeText ? 0 : Self.slotWidth(faceSize: faceSize) + 2 * Theme.Spacing.m + 72
        let lines = RowText.lines(preview, font: RowText.subheadline(), width: RowText.rowWidth - beside, limit: isLargeText ? 4 : 2)
        return RoomRowShape(preview: max(lines, 1))
    }

    private func details(_ shape: RoomRowShape) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
            HStack(spacing: Theme.Spacing.s) {
                Text(row.room.name).font(.body.weight(.semibold)).fadeTruncation().lineLimit(isLargeText ? 3 : 1)
                Text("\(row.memberCount) bots").font(.footnote).foregroundStyle(.secondary).fadeTruncation().lineLimit(1)
            }
            if let preview = row.preview {
                Text(preview)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fadeTruncation()
                    .lineLimit(shape.preview, reservesSpace: true)
                    .accessibilityIdentifier("room.preview")
            } else {
                Text("No messages yet")
                    .font(.subheadline)
                    .foregroundStyle(.tertiary)
                    .fadeTruncation()
                    .lineLimit(shape.preview, reservesSpace: true)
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
