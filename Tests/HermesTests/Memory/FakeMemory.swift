import Foundation
import HermesCore
import Synchronization

/// Scriptable `MemoryServicing`. The entry store behaves like the server's: an entry is named by a digest of its text, so
/// an edit or delete of an entry whose text changed (or that is gone) fails as `MemoryError.entryChanged`; an edit over the
/// file's budget is `rejected`. Every call is recorded in `calls`.
final class FakeMemory: MemoryServicing {
    struct State {
        var calls: [String] = []
        /// Entry texts per profile (`""` = the default agent) and file.
        var files: [String: [MemoryFile: [String]]] = [:]
        var settings: [String: MemorySettings] = [:]
        var status = MemoryStatus()
        var providerConfig = MemoryProviderConfig(name: "retaindb", label: "Retaindb", fields: [])
        var listError: (any Error)?
        var statusError: (any Error)?
        var writeError: (any Error)?
        var providerError: (any Error)?
        /// Held (after `memoryEntries` captured its answer) until the gate opens.
        var listGate: AsyncGate?
        /// Held (after `deleteMemoryEntry` was recorded) until the gate opens.
        var deleteGate: AsyncGate?
        var saved: [(name: String, values: [String: JSONValue])] = []
        var selected: [String] = []
    }

    let state = Mutex(State())

    var calls: [String] { state.withLock { $0.calls } }

    func calls(prefix: String) -> [String] { calls.filter { $0.hasPrefix(prefix) } }

    func update(_ body: (inout State) -> Void) {
        state.withLock { body(&$0) }
    }

    /// The server's digest of an entry's text (any stable function of the text will do here).
    static func fingerprint(_ text: String) -> String {
        String(text.unicodeScalars.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1.value)) &* 1_099_511_628_211 }, radix: 16)
    }

    static func id(_ file: MemoryFile, index: Int, text: String) -> String {
        "memory:\(file == .memory ? "memory" : "profile"):\(index):\(fingerprint(text))"
    }

    func seed(_ texts: [String], file: MemoryFile = .memory, profile: String? = nil) {
        state.withLock { $0.files[profile ?? "", default: [:]][file] = texts }
    }

    func texts(_ file: MemoryFile = .memory, profile: String? = nil) -> [String] {
        state.withLock { $0.files[profile ?? ""]?[file] ?? [] }
    }

    private func record(_ call: String) {
        state.withLock { $0.calls.append(call) }
    }

    /// The file and position of the entry whose digest `id` carries.
    private func locate(_ id: String, in files: [MemoryFile: [String]]) -> (file: MemoryFile, index: Int)? {
        let parts = id.split(separator: ":").map(String.init)
        guard parts.count == 4, let file = MemoryFile(rawValue: parts[1] == "profile" ? "user" : parts[1]) else { return nil }
        guard let index = files[file]?.firstIndex(where: { Self.fingerprint($0) == parts[3] }) else { return nil }
        return (file, index)
    }

    func memoryEntries(profile: String?) async throws -> [MemoryEntry] {
        record("memoryEntries \(profile ?? "-")")
        let (files, error, gate) = state.withLock { ($0.files[profile ?? ""] ?? [:], $0.listError, $0.listGate) }
        await gate?.wait()
        if let error { throw error }
        return MemoryFile.allCases.flatMap { file in
            (files[file] ?? []).enumerated().map { index, text in
                MemoryEntry(
                    id: Self.id(file, index: index, text: text), file: file, fingerprint: Self.fingerprint(text),
                    text: String(text.prefix(MemoryEntry.graphBodyLimit))
                )
            }
        }
    }

    func memoryEntryText(id: String, profile: String?) async throws -> String {
        record("memoryEntryText \(id)")
        let files = state.withLock { $0.files[profile ?? ""] ?? [:] }
        guard let found = locate(id, in: files) else { throw MemoryError.entryChanged }
        return files[found.file]?[found.index] ?? ""
    }

    func updateMemoryEntry(id: String, text: String, profile: String?) async throws {
        record("updateMemoryEntry \(id) \(text)")
        try state.withLock { state in
            if let error = state.writeError { throw error }
            let key = profile ?? ""
            guard let found = locate(id, in: state.files[key] ?? [:]) else { throw MemoryError.entryChanged }
            var texts = state.files[key]?[found.file] ?? []
            texts[found.index] = text
            let limit = (state.settings[key] ?? MemorySettings()).limit(of: found.file)
            let total = MemoryText.characterCount(of: texts)
            if total > limit {
                throw MemoryError.rejected("Replacement would put memory at \(total)/\(limit) chars. Shorten the new content.")
            }
            state.files[key]?[found.file] = texts
        }
    }

    func deleteMemoryEntry(id: String, profile: String?) async throws {
        record("deleteMemoryEntry \(id)")
        let gate = state.withLock { $0.deleteGate }
        await gate?.wait()
        try state.withLock { state in
            if let error = state.writeError { throw error }
            let key = profile ?? ""
            guard let found = locate(id, in: state.files[key] ?? [:]) else { throw MemoryError.entryChanged }
            state.files[key]?[found.file]?.remove(at: found.index)
        }
    }

    func memorySettings(profile: String?) async throws -> MemorySettings {
        record("memorySettings \(profile ?? "-")")
        return state.withLock { $0.settings[profile ?? ""] ?? MemorySettings() }
    }

    func setMemoryFile(_ file: MemoryFile, enabled: Bool, profile: String?) async throws {
        record("setMemoryFile \(file.rawValue) \(enabled)")
        try state.withLock { state in
            if let error = state.writeError { throw error }
            var settings = state.settings[profile ?? ""] ?? MemorySettings()
            if file == .memory { settings.memoryEnabled = enabled } else { settings.userProfileEnabled = enabled }
            state.settings[profile ?? ""] = settings
        }
    }

    func memoryStatus(profile: String?) async throws -> MemoryStatus {
        record("memoryStatus \(profile ?? "-")")
        return try state.withLock { state in
            if let error = state.statusError { throw error }
            return state.status
        }
    }

    func selectMemoryProvider(_ name: String, profile: String?) async throws {
        record("selectMemoryProvider \(name)")
        try state.withLock { state in
            if let error = state.providerError { throw error }
            state.status.active = name
            state.selected.append(name)
        }
    }

    func memoryProviderConfig(name: String, profile: String?) async throws -> MemoryProviderConfig {
        record("memoryProviderConfig \(name)")
        return try state.withLock { state in
            if let error = state.providerError { throw error }
            return state.providerConfig
        }
    }

    func saveMemoryProviderConfig(name: String, values: [String: JSONValue], profile: String?) async throws {
        record("saveMemoryProviderConfig \(name)")
        try state.withLock { state in
            if let error = state.providerError { throw error }
            state.saved.append((name, values))
            state.status.active = name
        }
    }

    func resetMemory(_ target: MemoryResetTarget, profile: String?) async throws -> [String] {
        record("resetMemory \(target.rawValue) \(profile ?? "-")")
        return try state.withLock { state in
            if let error = state.writeError { throw error }
            let key = profile ?? ""
            let files: [MemoryFile] = switch target {
            case .all: MemoryFile.allCases
            case .memory: [.memory]
            case .user: [.user]
            }
            var deleted: [String] = []
            for file in files where !(state.files[key]?[file] ?? []).isEmpty {
                state.files[key]?[file] = []
                deleted.append(file.fileName)
            }
            return deleted
        }
    }
}
