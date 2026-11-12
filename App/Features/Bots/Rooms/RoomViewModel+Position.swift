import Foundation

/// A group chat opens where the reader left it in the middle, as a chat does (`ChatViewModel.adoptOpeningPosition`): the
/// transcript's first layout puts the saved row back at its place on screen, nothing follows the end and the jump button offers
/// it, with a dot when messages arrived below while the reader was away.
extension RoomViewModel {
    /// Whether an entry is the same row the next time: a message or note of the log, not a message still on its way, an
    /// approval or retry card, the pause, a typing row or the welcome.
    nonisolated static func isStablePositionID(_ id: String) -> Bool {
        !["pending:", "approval:", "retry:", "typing:", "room."].contains { id.hasPrefix($0) }
    }

    /// Remembers where the reader is (the transcript tells when a scroll comes to rest, on leaving and on backgrounding).
    func savePosition(_ position: TranscriptPosition) {
        positions?.save(position, for: TranscriptPositionStore.key(room: room.roomID))
    }

    /// Takes the saved position once the room has rows (from the cached log in the first frame, else from the first read).
    func adoptOpeningPosition() {
        guard !didAdoptPosition, !rows.isEmpty else { return }
        didAdoptPosition = true
        guard let position = positions?.position(for: TranscriptPositionStore.key(room: room.roomID)), !position.isAtEnd else { return }
        restoredPosition = position
        openPosition = position
    }

    /// The server answered: whatever is newer than the last row the reader saw sits below the restored place. Looked at once.
    func noteNewContentBelow() {
        guard let position = restoredPosition else { return }
        restoredPosition = nil
        guard let seenLast = position.lastID else { return }
        unreadBelow = rows.last { Self.isStablePositionID($0.id) }?.id != seenLast
    }
}
