import Foundation
import HermesCore
import Observation

/// Edits an agent's instructions (SOUL.md). Saving is conflict-safe: the file is read again right before the write, and a
/// text that changed since this editor opened it (another device, Desktop) is offered as "keep mine / use theirs" instead
/// of being overwritten silently.
@MainActor
@Observable
final class InstructionsEditorViewModel {
    let name: String
    var text: String
    /// What the server held when the editor opened (or was last reloaded); the edit is judged against it.
    private(set) var baseline: String
    private(set) var isSaving = false
    private(set) var isRefreshing = false
    /// The server's text when it no longer matches `baseline`: the screen asks what to do.
    var conflict: String?
    var error: String?

    @ObservationIgnored private let gateway: any GatewayServicing
    @ObservationIgnored private let dashboard: any DashboardServicing
    /// Called with the text the server now holds after a save.
    @ObservationIgnored var onSaved: ((String) -> Void)?

    init(name: String, text: String, gateway: any GatewayServicing, dashboard: any DashboardServicing) {
        self.name = name
        self.text = text
        baseline = text
        self.gateway = gateway
        self.dashboard = dashboard
    }

    var hasChanges: Bool { text != baseline }

    /// Reads the instructions from the server when the editor opens: untouched text is replaced by the fresh copy;
    /// a text the user already started editing is kept (the save-time check catches a difference).
    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        guard let fresh = try? await dashboard.soul(profile: name), fresh != baseline else { return }
        if !hasChanges { text = fresh }
        baseline = fresh
    }

    /// Saves unless the server's text changed since `baseline`. Returns true when the text was stored.
    func save() async -> Bool {
        guard !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }
        error = nil
        do {
            let current = try await dashboard.soul(profile: name)
            if current != baseline {
                conflict = current
                return false
            }
            return try await store(text)
        } catch {
            self.error = "Couldn't save the instructions. \(ErrorText.describe(error, subject: "agent"))"
            return false
        }
    }

    /// "Keep mine": writes the edit over whatever the server holds now.
    func overwrite() async -> Bool {
        guard !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }
        conflict = nil
        error = nil
        do {
            return try await store(text)
        } catch {
            self.error = "Couldn't save the instructions. \(ErrorText.describe(error, subject: "agent"))"
            return false
        }
    }

    /// "Use theirs": drops the edit and shows what the server holds.
    func adoptServerText() {
        guard let conflict else { return }
        text = conflict
        baseline = conflict
        self.conflict = nil
    }

    private func store(_ newText: String) async throws -> Bool {
        let result = try await gateway.configureProfile(name: name, changes: ProfileChanges(soul: newText))
        guard result.applied.soul == true else {
            error = "Couldn't save the instructions. Hermes did not store the change."
            return false
        }
        baseline = newText
        onSaved?(newText)
        return true
    }
}
