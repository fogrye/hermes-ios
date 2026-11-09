import Foundation
import HermesChat
import HermesCore
import SwiftUI

/// How an artifact reads in the list and on its page: glyph, headline, the "Created · +13 · 2:14 PM · 1 KB" line.
extension Artifact {
    /// The kind of file it is, from its name (`nil` for code, pages and web addresses).
    var fileKind: FileKind? {
        guard path != nil else { return nil }
        return FileKind(name: title)
    }

    var symbolName: String {
        if let fileKind { return fileKind.symbolName }
        switch kind {
        case .page: return language == "svg" ? "square.on.circle" : "globe"
        case .code: return "chevron.left.forwardslash.chevron.right"
        default: return "photo"
        }
    }

    var symbolColor: Color {
        if let fileKind { return fileKind.symbolColor }
        switch kind {
        case .page: return .orange
        case .code: return .indigo
        default: return .teal
        }
    }

    /// What happened, in words, for these events (all of the artifact's, or one turn's).
    func headline(of events: [ArtifactEvent]) -> String {
        guard let first = events.first, let last = events.last else { return "" }
        if last.action == .deleted { return "Deleted" }
        let edits = events.dropFirst().filter { $0.action == .edited }.count
        switch first.action {
        case .created: return edits > 0 ? "Created · edited \(edits == 1 ? "once" : "\(edits)×")" : "Created"
        case .edited:
            let total = events.filter { $0.action == .edited }.count
            return total > 1 ? "Edited \(total)×" : "Edited"
        case .wrote: return "Written"
        case .deleted: return "Deleted"
        case .produced: return "Made by a command"
        case .delivered: return "Delivered"
        case .attached: return "Attached"
        case .referenced: return "File on the host"
        case .shown:
            let versions = events.filter { $0.content != nil }.count
            return versions > 1 ? "\(versions) versions" : kind == .page ? "Written in a reply" : "Shown in a reply"
        }
    }

    /// The row's second line. `turn`: describe only that turn's events.
    func detailLine(turn: Int?, state: ArtifactFileState?, now: Date = .now) -> String {
        let events = turn.map { events(inTurn: $0) } ?? self.events
        var parts = [headline(of: events)]
        var added = 0
        var removed = 0
        for event in events {
            guard let diff = event.diff, !diff.isCreation else { continue }
            added += diff.added
            removed += diff.removed
        }
        if added + removed > 0 { parts.append("+\(added) −\(removed)") }
        if let date = events.last?.date { parts.append(Self.time(date, now: now)) }
        if state?.freshness.isProblem != true, let size = state?.entry?.size {
            parts.append(Self.sizeFormatter.string(fromByteCount: size))
        }
        return parts.joined(separator: " · ")
    }

    static func time(_ date: Date, now: Date) -> String {
        if Calendar.current.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private static let sizeFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    /// The text a copy or a share hands on: a block's newest version, or what the newest `write_file` wrote.
    var latestText: String? { events.last { $0.content != nil }?.content }

    /// A file name for exporting text: the title with the extension of its language.
    var exportName: String {
        if path != nil { return title }
        let ext = Self.extensions[language ?? ""] ?? (kind == .page ? "html" : "txt")
        let base = title.replacingOccurrences(of: "/", with: "-")
        return FilePaths.extension(of: base) == ext ? base : "\(base).\(ext)"
    }

    private static let extensions: [String: String] = [
        "swift": "swift", "python": "py", "javascript": "js", "typescript": "ts", "html": "html", "svg": "svg", "css": "css",
        "json": "json", "yaml": "yaml", "toml": "toml", "shell": "sh", "bash": "sh", "rust": "rs", "go": "go", "java": "java",
        "kotlin": "kt", "ruby": "rb", "cpp": "cpp", "c": "c", "csharp": "cs", "sql": "sql", "markdown": "md", "php": "php",
    ]
}

extension ArtifactFreshness {
    /// A short note for the list; `nil` while nothing is wrong or nothing is known.
    var note: String? {
        switch self {
        case .unknown, .current: nil
        case .changed: "Changed on the host"
        case .missing: "Not on the host"
        case .deleted: "Deleted"
        }
    }

    /// The note for a list row, short enough to stay on its second line.
    var rowNote: String? {
        switch self {
        case .unknown, .current: nil
        case .changed: "Changed"
        case .missing: "Not on the host"
        case .deleted: "Deleted"
        }
    }

    var isProblem: Bool { note != nil }
}
