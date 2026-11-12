import Observation

/// Which file's viewer is being prepared after a tap. Opening one derives the chat's artifacts first (off the main actor, and
/// on a long chat that takes a moment), so the sheet does not come up at once: the thumbnail that was tapped shows a spinner
/// until it does. Observed by that thumbnail only (its body reads `path`), never by the rows around it.
@MainActor
@Observable
final class FileOpeningState {
    private(set) var path: String?

    func begin(_ path: String) { self.path = path }

    /// A later tap on another file has already taken over when an earlier one finishes.
    func end(_ path: String) {
        if self.path == path { self.path = nil }
    }
}
