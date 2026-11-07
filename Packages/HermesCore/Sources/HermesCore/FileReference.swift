import Foundation

/// `@file:` / `@folder:` context references: what a message carries so the agent reads a file or a folder
/// (`REFERENCE_PATTERN` and `format_reference_value` of `agent/context_references.py`, `formatRefValue` of Desktop).
public enum FileReference {
    /// The reference for `path`. A path inside `folder` (the chat's working folder) is written relative to it, as Desktop
    /// does, anything else absolute.
    public static func mention(path: String, isDirectory: Bool, relativeTo folder: String? = nil) -> String {
        var value = path
        if let folder, let relative = FilePaths.relative(path, to: folder), relative != "." { value = relative }
        return "@\(isDirectory ? "folder" : "file"):\(quoted(value))"
    }

    /// `value` as the reference pattern reads it back whole: a bare value is `\S+`, so anything with whitespace, brackets,
    /// angle brackets or quotes goes in the first quote kind it does not contain (a value with all three stays bare, like
    /// the server's formatter).
    public static func quoted(_ value: String) -> String {
        let needsQuoting = value.unicodeScalars.contains { scalar in
            scalar.properties.isWhitespace || "()[]{}<>\"'`".unicodeScalars.contains(scalar)
        }
        guard needsQuoting else { return value }
        for quote in ["`", "\"", "'"] where !value.contains(quote) { return quote + value + quote }
        return value
    }
}
