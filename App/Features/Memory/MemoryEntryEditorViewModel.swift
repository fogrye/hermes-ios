import Foundation
import HermesCore
import Observation

/// Edits one memory entry. Saving is conflict-safe: the server names the entry by a digest of its text, so a save of an
/// entry that changed meanwhile (the agent consolidating its notes, another device, Desktop) is refused instead of
/// overwriting. The editor then looks the entry up again and offers "keep mine / use theirs" with the server's text shown;
/// an entry that is gone cannot be saved over at all.
@MainActor
@Observable
final class MemoryEntryEditorViewModel {
    /// What the server holds now where the edited entry was.
    struct Conflict: Equatable {
        /// The entry at the edited entry's position, as it reads now; `nil` when the file has no entry there any more.
        var theirs: MemoryEntry?
    }

    let file: MemoryFile
    var text: String
    /// What the server held when the editor opened (or was last reloaded); the edit is judged against it.
    private(set) var baseline: String
    private(set) var isSaving = false
    private(set) var isLoading = false
    var conflict: Conflict?
    var error: String?

    /// The entry's id: its text's digest changes with every edit, so it is replaced when the editor adopts newer text.
    private(set) var entryID: String
    private let fileIndex: Int
    /// The other entries of the file, for the budget; refreshed when a conflict reloads the list.
    private var otherTexts: [String]
    private let limit: Int

    @ObservationIgnored private let profile: String?
    @ObservationIgnored private let memory: any MemoryServicing
    /// Called with the text the server now holds after a save.
    @ObservationIgnored var onSaved: ((String) -> Void)?

    init(
        entry: MemoryEntry, fileIndex: Int, otherTexts: [String], limit: Int, profile: String?, memory: any MemoryServicing
    ) {
        file = entry.file
        text = entry.text
        baseline = entry.text
        entryID = entry.id
        self.fileIndex = fileIndex
        self.otherTexts = otherTexts
        self.limit = limit
        self.profile = profile
        self.memory = memory
    }

    // MARK: Derived

    var hasChanges: Bool { MemoryText.normalized(text) != MemoryText.normalized(baseline) }

    /// The file's budget as it would stand after saving.
    var projectedUsage: MemoryUsage {
        MemoryUsage(texts: otherTexts + [MemoryText.normalized(text)], limit: limit)
    }

    var isOverBudget: Bool { projectedUsage.used > limit }

    /// Why the text cannot be saved as it stands (shown under the editor), or `nil`.
    var problem: String? {
        if MemoryText.normalized(text).isEmpty { return "A memory can't be empty. Delete it instead." }
        if MemoryText.containsDelimiterLine(text) { return "A line with only § splits a memory in two. Remove it." }
        if isOverBudget {
            return "\((projectedUsage.used - limit).formatted()) characters over the limit. Shorten the text."
        }
        return nil
    }

    var canSave: Bool { hasChanges && problem == nil && !isSaving }

    // MARK: Opening

    /// Reads the entry whole when the editor opens (the list holds a cut copy of a long one): untouched text is replaced
    /// by the fresh copy; a text the user already started editing is kept.
    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        guard let fresh = try? await memory.memoryEntryText(id: entryID, profile: profile), fresh != baseline else { return }
        if !hasChanges { text = fresh }
        baseline = fresh
    }

    // MARK: Saving

    /// Saves unless the entry changed since it was opened. Returns true when the text was stored.
    func save() async -> Bool {
        guard canSave else { return false }
        isSaving = true
        defer { isSaving = false }
        error = nil
        return await store(id: entryID)
    }

    /// "Keep mine": writes the edit over the entry that now stands where this one was.
    func keepMine() async -> Bool {
        guard let theirs = conflict?.theirs, !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }
        conflict = nil
        error = nil
        return await store(id: theirs.id)
    }

    /// "Use theirs": drops the edit and shows what the server holds.
    func adoptTheirs() {
        guard let theirs = conflict?.theirs else { return }
        text = theirs.text
        baseline = theirs.text
        entryID = theirs.id
        conflict = nil
    }

    private func store(id: String) async -> Bool {
        let newText = MemoryText.normalized(text)
        do {
            try await memory.updateMemoryEntry(id: id, text: newText, profile: profile)
            baseline = newText
            onSaved?(newText)
            return true
        } catch MemoryError.entryChanged {
            await resolveConflict()
            return false
        } catch MemoryError.rejected(let detail) {
            error = "Hermes didn't save the memory. \(detail)"
            return false
        } catch {
            self.error = "Couldn't save the memory. \(ErrorText.describe(error, subject: "memory"))"
            return false
        }
    }

    /// The entry changed since it was listed: look at what the file holds now.
    private func resolveConflict() async {
        let fresh: [MemoryEntry]
        do {
            fresh = try await memory.memoryEntries(profile: profile).filter { $0.file == file }
        } catch {
            self.error = "Couldn't save the memory. \(ErrorText.describe(error, subject: "memory"))"
            return
        }
        otherTexts = fresh.enumerated().filter { $0.offset != fileIndex }.map(\.element.text)
        // The edited entry is the one that now stands at its old position in the file (an edit keeps the position).
        var theirs = fileIndex < fresh.count ? fresh[fileIndex] : nil
        if let cut = theirs, cut.isTruncated, let whole = try? await memory.memoryEntryText(id: cut.id, profile: profile) {
            theirs?.text = whole
        }
        conflict = Conflict(theirs: theirs)
    }
}
