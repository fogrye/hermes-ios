import Foundation
import HermesCore

/// The files of the next message: read off the main actor, kept in the composer (removable) and uploaded when the
/// message is sent (`deliver`). A group chat message takes at most 8 files, 15 MB each and 25 MB together.
extension RoomViewModel {
    /// Reads several files at once off the main actor and appends them in the order given. The returned task ends when
    /// every file has landed or failed.
    @discardableResult
    func attach(inOrder loads: [@concurrent @Sendable () async throws -> PendingAttachment]) -> Task<Void, Never> {
        loadingAttachmentCount += loads.count
        attachmentError = nil
        return Task { [weak self] in
            let loading = loads.map { load in Task { try await load() } }
            for task in loading {
                self?.finishLoading(await task.result)
            }
        }
    }

    func removeAttachment(id: PendingAttachment.ID) {
        attachments.removeAll { $0.id == id }
        attachmentError = nil
    }

    private func finishLoading(_ result: Result<PendingAttachment, any Error>) {
        loadingAttachmentCount = max(0, loadingAttachmentCount - 1)
        switch result {
        case let .success(file):
            if let problem = Self.problem(adding: file, to: attachments) {
                attachmentError = problem
            } else {
                attachments.append(file)
            }
        case let .failure(error):
            attachFailed(error)
            attachmentError = (error as? any LocalizedError)?.errorDescription ?? "Couldn't attach that file."
        }
    }

    /// Why a group chat message cannot take `file` on top of `files`, or `nil`.
    nonisolated static func problem(adding file: PendingAttachment, to files: [PendingAttachment]) -> String? {
        if files.count >= RoomAttachment.maxPerMessage {
            return "A group chat message takes up to \(RoomAttachment.maxPerMessage) files."
        }
        if file.data.count > RoomAttachment.maxBytes {
            return "\(file.filename) is larger than \(ChatFormat.fileSize(RoomAttachment.maxBytes)); a group chat takes files up to that size."
        }
        if files.reduce(file.data.count, { $0 + $1.data.count }) > RoomAttachment.maxTotalBytes {
            return "The files are over \(ChatFormat.fileSize(RoomAttachment.maxTotalBytes)) together; a group chat message takes no more."
        }
        return nil
    }

    /// The name the gateway stores a file under: a bare name (no folders or control characters), at most 255 characters.
    nonisolated static func uploadName(_ filename: String) -> String {
        let cleaned = String(filename.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.map { scalar in
            "/\\".unicodeScalars.contains(scalar) || CharacterSet.controlCharacters.contains(scalar) ? "-" : Character(scalar)
        })
        let trimmed = String(cleaned.prefix(255))
        return trimmed.isEmpty || trimmed == "." || trimmed == ".." ? "file" : trimmed
    }
}
