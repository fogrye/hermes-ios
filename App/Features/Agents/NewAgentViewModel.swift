import Foundation
import HermesCore
import Observation

/// The New Agent sheet: the handle (checked as it is typed), the look (title, description, color, photo) and the advanced
/// options of `profiles.create` (start from another agent, model, instructions, bundled skills, API keys).
///
/// `create()` runs the whole flow: create the profile, store the photo, write the look into `ui_meta`, refresh the roster
/// and hand the finished agent back, so the caller can open its Bot Chat. A step after the create that fails leaves the
/// agent in place and reports what is missing (it can be finished on the agent's page).
@MainActor
@Observable
final class NewAgentViewModel {
    enum Phase: Equatable {
        case editing
        case creating
    }

    // MARK: Form

    /// The handle as typed (`AgentHandle.normalized` turns it into the profile name).
    var handle = ""
    var title = ""
    var details = ""
    var colorHex: String?
    /// The chosen shape; `nil` leaves it to Desktop's default for the handle.
    var shape: AvatarShape?
    /// An emoji shown instead of the initials.
    var emoji = ""
    /// A chosen photo, already downscaled (JPEG, or PNG when it has transparency).
    var photo: Data?
    var photoMimeType = "image/jpeg"

    // MARK: Advanced

    /// The agent to copy (config, skills, instructions, memory); `nil` starts fresh.
    var cloneFrom: String?
    var model: ModelSelection?
    var instructions = ""
    var withoutBundledSkills = false
    var copyAPIKeys = true

    // MARK: State

    private(set) var phase: Phase = .editing
    /// What went wrong, shown in the sheet. Cleared by the next attempt.
    var errorMessage: String?
    /// The handle the user typed by hand: while it was not, it follows the title.
    private var handleWasEdited = false

    @ObservationIgnored private let gateway: any GatewayServicing
    @ObservationIgnored private let bots: BotsViewModel
    @ObservationIgnored private let now: () -> Date
    let catalog: ModelCatalog
    let filter: ModelFilterStore

    init(
        gateway: any GatewayServicing,
        bots: BotsViewModel,
        catalog: ModelCatalog,
        filter: ModelFilterStore,
        cloneFrom: String? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.now = now
        self.gateway = gateway
        self.bots = bots
        self.catalog = catalog
        self.filter = filter
        if let cloneFrom, let source = bots.bot(named: cloneFrom) {
            self.cloneFrom = cloneFrom
            title = AgentHandle.duplicateTitle(of: source.title)
            handle = AgentHandle.duplicateName(of: cloneFrom, existing: bots.bots.map(\.name)) ?? ""
            handleWasEdited = true
            colorHex = source.meta?.color
            shape = source.meta?.shape.map { AvatarShape(wire: $0, name: source.name) }
            emoji = source.meta?.emoji ?? ""
            details = source.description ?? ""
        }
    }

    // MARK: Derived

    var name: String { AgentHandle.normalized(handle) }
    var isCreating: Bool { phase == .creating }
    var existingNames: [String] { bots.bots.map(\.name) }
    var problem: AgentHandle.Problem? { AgentHandle.problem(with: name, existing: existingNames) }
    var canCreate: Bool { problem == nil && !isCreating }

    /// The agents a new one can start from: Hermes first, then the others.
    var sources: [BotProfile] {
        bots.bots.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    /// The text under the handle field: why it cannot be used. Silent while nothing has been typed.
    var handleMessage: String? {
        guard !handle.isEmpty, let problem else { return nil }
        switch problem {
        case .empty: return nil
        case .invalidCharacters: return "Use lowercase letters, digits, - and _, starting with a letter or digit."
        case .tooLong: return "At most \(AgentHandle.maxLength) characters."
        case .reserved: return "“\(name)” is reserved. Pick another handle."
        case .taken: return "An agent called “\(name)” already exists."
        }
    }

    var sourceTitle: String {
        cloneFrom.flatMap { bots.bot(named: $0)?.title } ?? "Fresh"
    }

    // MARK: Editing

    /// The title was typed: the handle follows it until the user edits the handle.
    func titleChanged() {
        guard !handleWasEdited else { return }
        handle = AgentHandle.suggestedHandle(from: title)
    }

    func handleChanged() {
        handleWasEdited = true
    }

    // MARK: Create

    /// Creates the agent. Returns it (as the roster now lists it) when it exists afterwards, `nil` when the create itself
    /// failed (`errorMessage` says why; the form stays as it was).
    func create() async -> BotProfile? {
        guard canCreate else { return nil }
        phase = .creating
        errorMessage = nil
        defer { phase = .editing }
        let name = name
        let newProfile = NewProfile(
            name: name,
            description: details.trimmingCharacters(in: .whitespacesAndNewlines),
            cloneFrom: cloneFrom,
            noSkills: withoutBundledSkills,
            soul: instructions.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty,
            model: model,
            mirrorCredentials: copyAPIKeys
        )
        let created: ProfileCreation
        do {
            created = try await gateway.createProfile(newProfile)
        } catch {
            errorMessage = Self.createFailure(error, name: name)
            return nil
        }

        var leftOut: [String] = []
        if newProfile.model != nil, !created.modelSet { leftOut.append("its model") }
        if let photo {
            do {
                try await gateway.setProfileAvatar(name: name, imageData: photo, mimeType: photoMimeType)
            } catch {
                leftOut.append("its photo")
            }
        }
        let look = look(hasPhoto: photo != nil && !leftOut.contains("its photo"))
        if !look.isEmpty {
            do {
                if try await BotMetaWriter(gateway: gateway).write(profile: name, changes: look) != .saved { leftOut.append("its look") }
            } catch {
                leftOut.append("its look")
            }
        }
        await bots.refresh()
        if let photo, !leftOut.contains("its photo") { await bots.setAvatar(photo, for: name) }
        guard let agent = bots.bot(named: name) else {
            errorMessage = "“\(name)” was created, but it did not show up yet. Pull to refresh the Bots tab."
            return nil
        }
        if !leftOut.isEmpty {
            // The agent exists; what did not land can be finished on its page.
            notice = "\(agent.title) was created, but \(leftOut.joined(separator: " and ")) could not be saved."
        }
        return agent
    }

    /// A non-fatal remark about a created agent (shown by the caller as a toast after the sheet closes).
    private(set) var notice: String?

    private func look(hasPhoto: Bool) -> [String: JSONValue] {
        var look: [String: JSONValue] = [:]
        if let title = title.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty { look["title"] = .string(title) }
        if let colorHex { look["color"] = .string(colorHex) }
        if let shape { look["shape"] = .string(shape.wire) }
        if let emoji = String(emoji.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1)).nonEmpty { look["emoji"] = .string(emoji) }
        if colorHex != nil || shape != nil || !emoji.isEmpty { look["custom"] = .bool(true) }
        // Desktop orders the roster by the newer of creation and last message: a new agent tops the list.
        look["created"] = .number((now().timeIntervalSince1970 * 1000).rounded())
        if hasPhoto { look["imageKind"] = .string("photo") }
        return look
    }

    /// The server's own words for a refused name (taken, reserved, invalid), else the usual failure text.
    nonisolated static func createFailure(_ error: any Error, name: String) -> String {
        if case let GatewayError.rpc(code, message) = error, code == 4062 {
            let lowered = message.lowercased()
            if lowered.contains("reserved") { return "“\(name)” is reserved. Pick another handle." }
            if lowered.contains("exist") { return "An agent called “\(name)” already exists." }
            return message
        }
        return "Couldn't create the agent. \(ErrorText.describe(error, subject: "agent"))"
    }
}

extension String {
    nonisolated var nonEmpty: String? { isEmpty ? nil : self }
}
