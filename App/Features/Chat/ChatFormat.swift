import Foundation
import HermesChat
import HermesCore

/// Pure text helpers for transcript rows (kept out of `body` and unit-tested).
enum ChatFormat {
    /// "8s", "1m 05s" — whole seconds, used for live timers and turn durations.
    nonisolated static func elapsed(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval.rounded(.down)))
        if seconds < 60 { return "\(seconds)s" }
        return "\(seconds / 60)m \(String(format: "%02d", seconds % 60))s"
    }

    /// "0:07", "12:03" — the recording timer.
    nonisolated static func clock(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval.rounded(.down)))
        return "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
    }

    /// Tool durations: "0.4s" under ten seconds, then whole seconds.
    nonisolated static func toolDuration(_ interval: TimeInterval) -> String {
        if interval < 10 { return String(format: "%.1fs", max(0, interval)) }
        return elapsed(interval)
    }

    /// "Thinking" while streaming; "Thought for 12s" / "Thought briefly" / "Thought" once settled.
    nonisolated static func reasoningTitle(isStreaming: Bool, duration: TimeInterval?) -> String {
        if isStreaming { return "Thinking" }
        guard let duration else { return "Thought" }
        if duration < 1 { return "Thought briefly" }
        return "Thought for \(elapsed(duration))"
    }

    /// Caps very long tool payloads before they reach `Text` (the sections scroll, but layout cost grows with length).
    /// The cheap UTF-8 length (O(1) for native strings) rules out the common small payload before any character walk.
    nonisolated static func clipped(_ text: String, limit: Int = 12_000) -> String {
        guard text.utf8.count > limit else { return text }
        let total = text.count
        guard total > limit else { return text }
        return String(text.prefix(limit)) + "\n… (\(total - limit) more characters)"
    }

    /// Pretty text of a tool argument/result value, clipped for display; `nil` when there is nothing to show.
    nonisolated static func payload(_ value: JSONValue?) -> String? {
        fullPayload(value).map { clipped($0) }
    }

    /// The same text, never clipped (what "Copy result" puts on the pasteboard).
    nonisolated static func fullPayload(_ value: JSONValue?) -> String? {
        guard let value, !value.isNull else { return nil }
        switch value {
        case let .object(object) where object.isEmpty: return nil
        case let .array(array) where array.isEmpty: return nil
        default: break
        }
        let text = value.prettyPrinted().trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// File name part of a host path.
    nonisolated static func basename(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    nonisolated static func fileSize(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
