import Foundation
import HermesCore

/// A file or folder a tool call worked on, as the call wrote it (relative to the chat's folder, or absolute).
public struct ToolFile: Hashable, Sendable {
    public var path: String
    public var isFolder: Bool
    /// The call created or changed it (an edit tool), as opposed to reading or searching it.
    public var isChange: Bool

    public init(path: String, isFolder: Bool = false, isChange: Bool = false) {
        self.path = path
        self.isFolder = isFolder
        self.isChange = isChange
    }
}

extension ToolPresentation {
    /// The files and folders a tool call names: the `path` of an edit, read or search, and every file a V4A patch touches
    /// (`*** Update File:`, `*** Add File:`, `*** Move File: a -> b`; a deleted file is gone, so it is not offered). A failed
    /// edit changed nothing and names nothing. Pure: the caller resolves the paths against the chat's folder.
    public static func files(of tool: ToolActivity) -> [ToolFile] {
        let category = category(of: tool.name)
        guard category == .edit || category == .explore else { return [] }
        if category == .edit, tool.status == .failed { return [] }
        let isChange = category == .edit
        var found: [ToolFile] = []
        func add(_ file: ToolFile) {
            if !found.contains(where: { $0.path == file.path }) { found.append(file) }
        }
        let arguments = tool.arguments
        if let path = string(arguments, ["path", "file", "filepath"]) {
            // Searching and listing take a folder; everything else a file.
            let isFolder = tool.name == "search_files" || tool.name == "list_files"
            add(ToolFile(path: path, isFolder: isFolder, isChange: isChange))
        } else if tool.name == "search_files" || tool.name == "list_files" {
            // No path: the chat's own folder.
            add(ToolFile(path: ".", isFolder: true))
        }
        if isChange, let patch = arguments?["patch"]?.stringValue {
            for path in patchedFiles(in: patch) { add(ToolFile(path: path, isChange: true)) }
        }
        return found
    }

    /// The files a V4A patch adds, updates or moves to, in order.
    static func patchedFiles(in patch: String) -> [String] {
        var paths: [String] = []
        for line in patch.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            for prefix in ["*** Update File:", "*** Add File:"] where text.hasPrefix(prefix) {
                paths.append(String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces))
            }
            if text.hasPrefix("*** Move File:") {
                let move = String(text.dropFirst("*** Move File:".count))
                if let arrow = move.range(of: "->") {
                    paths.append(String(move[arrow.upperBound...]).trimmingCharacters(in: .whitespaces))
                }
            }
        }
        return paths.filter { !$0.isEmpty }
    }

    private static func string(_ value: JSONValue?, _ keys: [String]) -> String? {
        for key in keys {
            if let text = value?[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { return text }
        }
        return nil
    }
}
