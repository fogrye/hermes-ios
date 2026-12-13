import Foundation

/// "Read aloud" under a finished turn: speaks the same text Copy takes.
extension ChatViewModel {
    /// The transcript item being read aloud now, if it is in this chat.
    var readingAloudItemID: String? { voice.readAloud?.speakingItemID }

    func toggleReadAloud(turnItem id: String) {
        voice.readAloud?.toggle(itemID: id, text: turnText(endingAt: id), profile: target.profile)
    }
}
