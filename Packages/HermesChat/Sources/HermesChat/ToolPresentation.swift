import Foundation
import HermesCore

/// Mirrors Hermes Desktop's `run-summary.ts` categories.
public enum ToolCategory: String, Hashable, Sendable, CaseIterable {
    case edit, explore, search, read, browse, interact, analyze, run, delegate, other

    /// Clause order is fixed so a run always reads the same way.
    static let summaryOrder: [Self] = [.edit, .explore, .search, .read, .browse, .interact, .analyze, .run, .delegate, .other]

    var pastVerb: String {
        switch self {
        case .analyze: "Analyzed"
        case .browse: "Opened"
        case .delegate: "Delegated"
        case .edit: "Edited"
        case .explore: "Explored"
        case .interact: "Performed"
        case .other: "Used"
        case .read: "Read"
        case .run: "Ran"
        case .search: "Searched"
        }
    }

    var presentVerb: String {
        switch self {
        case .analyze: "Analyzing"
        case .browse: "Opening"
        case .delegate: "Delegating"
        case .edit: "Editing"
        case .explore: "Exploring"
        case .interact: "Performing"
        case .other: "Using"
        case .read: "Reading"
        case .run: "Running"
        case .search: "Searching"
        }
    }

    var nouns: (singular: String, plural: String) {
        switch self {
        case .analyze: ("image", "images")
        case .browse: ("page", "pages")
        case .delegate: ("task", "tasks")
        case .edit: ("file", "files")
        case .explore: ("file", "files")
        case .interact: ("browser action", "browser actions")
        case .other: ("tool", "tools")
        case .read: ("page", "pages")
        case .run: ("command", "commands")
        case .search: ("query", "queries")
        }
    }

    var symbol: String {
        switch self {
        case .edit: "pencil"
        case .explore: "doc.text.magnifyingglass"
        case .search: "magnifyingglass"
        case .read: "globe"
        case .browse: "safari"
        case .interact: "hand.tap"
        case .analyze: "eye"
        case .run: "terminal"
        case .delegate: "person.2"
        case .other: "wrench.and.screwdriver"
        }
    }
}

public struct ToolDescription: Hashable, Sendable {
    /// SF Symbol name.
    public var symbol: String
    /// "Running echo hi" / "Ran echo hi" / "Ran echo hi failed".
    public var title: String
    /// Longer context line (full command, path, query, URL…).
    public var detail: String?
    public var category: ToolCategory

    public init(symbol: String, title: String, detail: String?, category: ToolCategory) {
        self.symbol = symbol
        self.title = title
        self.detail = detail
        self.category = category
    }
}

public enum ToolPresentation {
    private static let editTools: Set<String> = ["edit_file", "patch", "write_file"]
    private static let categoryByName: [String: ToolCategory] = [
        "browser_navigate": .browse,
        "delegate_task": .delegate,
        "execute_code": .run,
        "list_files": .explore,
        "read_file": .explore,
        "search_files": .explore,
        "session_search_recall": .search,
        "terminal": .run,
        "vision_analyze": .analyze,
        "web_extract": .read,
        "web_search": .search,
    ]
    private static let symbolByName: [String: String] = ["web_search": "globe", "memory": "brain", "execute_code": "curlybraces"]

    public static func category(of toolName: String) -> ToolCategory {
        if editTools.contains(toolName) { return .edit }
        if let known = categoryByName[toolName] { return known }
        return toolName.hasPrefix("browser_") ? .interact : .other
    }

    /// "Running" / "Editing" … for the status line shown while a tool is being generated.
    public static func presentVerb(forToolNamed name: String) -> String {
        name == "skill_view" ? "Loading" : category(of: name).presentVerb
    }

    public static func describe(_ tool: ToolActivity) -> ToolDescription {
        if tool.name == "skill_view" {
            let name = firstString(tool.arguments, ["name"]).map { " \($0)" } ?? ""
            let title = (tool.status == .running ? "Loading skill" : "Loaded skill") + name + (tool.status == .failed ? " failed" : "")
            return ToolDescription(symbol: "book", title: title, detail: tool.context, category: .other)
        }
        let category = category(of: tool.name)
        let symbol = symbolByName[tool.name] ?? category.symbol
        let detail = detailText(for: tool, category: category)

        let verb: String
        switch tool.status {
        case .running: verb = category.presentVerb
        case .succeeded, .failed: verb = category.pastVerb
        }
        if tool.name == "execute_code" {
            return ToolDescription(symbol: symbol, title: codeTitle(for: tool.status), detail: detail, category: category)
        }
        var target = targetText(for: tool, category: category)
        if target.isEmpty { target = humanize(tool.name) }
        var title = "\(verb) \(target)"
        if tool.status == .failed { title += " failed" }
        return ToolDescription(symbol: symbol, title: title, detail: detail, category: category)
    }

    private static func codeTitle(for status: ToolActivity.Status) -> String {
        switch status {
        case .running: "Running code"
        case .succeeded: "Ran code"
        case .failed: "Ran code failed"
        }
    }

    /// "Ran 2 commands, explored 3 files" + ", 1 tool call failed". While any tool is running its category
    /// is narrated in the present tense.
    public static func summarize(_ tools: [ToolActivity]) -> String {
        summarize(tools, live: tools.contains { $0.status == .running })
    }

    /// `live` says the run is still in progress (the caller knows; between sequential calls nothing is pending).
    /// The category of the pending call — or else the most recent one — is narrated in the present tense.
    public static func summarize(_ tools: [ToolActivity], live: Bool) -> String {
        var groups: [ToolCategory: [ToolActivity]] = [:]
        var skillClauses: [String] = []
        for tool in tools {
            if tool.name == "skill_view" {
                let name = firstString(tool.arguments, ["name"]).map { " \($0)" } ?? ""
                skillClauses.append((live && tool.status == .running ? "Loading skill" : "Loaded skill") + name)
            } else {
                groups[category(of: tool.name), default: []].append(tool)
            }
        }

        let narrating = live ? (tools.first { $0.status == .running } ?? tools.last) : nil
        let liveCategory: ToolCategory? = narrating.flatMap { $0.name == "skill_view" ? nil : category(of: $0.name) }

        var clauses = skillClauses
        for category in ToolCategory.summaryOrder {
            guard let group = groups[category] else { continue }
            clauses.append(clause(category, group, live: category == liveCategory))
        }
        let failed = tools.filter { $0.status == .failed }.count
        if failed > 0 { clauses.append("\(failed) tool call\(failed == 1 ? "" : "s") failed") }

        return clauses.enumerated().map { index, text in index == 0 ? text : lowerFirst(text) }.joined(separator: ", ")
    }

    // MARK: - Internals

    private static func clause(_ category: ToolCategory, _ tools: [ToolActivity], live: Bool) -> String {
        let verb = live ? category.presentVerb : category.pastVerb
        let count = tools.reduce(0) { $0 + unitCount($1) }
        let target = count == 1 && category != .interact ? targetText(for: tools[0], category: category) : ""
        if !target.isEmpty, live || category != .run { return "\(verb) \(target)" }
        return "\(verb) \(count) \(count == 1 ? category.nouns.singular : category.nouns.plural)"
    }

    /// `web_extract` takes up to five URLs; count them rather than the call.
    private static func unitCount(_ tool: ToolActivity) -> Int {
        guard tool.name == "web_extract", let urls = tool.arguments?["urls"]?.arrayValue, !urls.isEmpty else { return 1 }
        return urls.count
    }

    private static func targetText(for tool: ToolActivity, category: ToolCategory) -> String {
        let args = tool.arguments
        switch category {
        case .run:
            return compact(firstString(args, ["command", "code"]) ?? tool.context ?? "")
        case .search:
            let query = firstString(args, ["query", "search_term"]) ?? tool.context
            return query.map { "“\(compact($0, max: 48))”" } ?? ""
        case .read, .browse:
            if let url = firstURL(args) ?? tool.context.flatMap(firstURL(in:)) {
                return host(of: url) ?? compact(url)
            }
            return compact(tool.context ?? "")
        case .edit, .explore:
            if let path = firstString(args, ["path", "file", "filepath"]) { return basename(of: path) }
            return compact(firstString(args, ["query", "pattern", "url"]) ?? tool.context ?? "")
        case .analyze, .delegate, .interact, .other:
            return compact(tool.context ?? firstString(args, ["question", "goal", "task", "query", "url", "path"]) ?? "")
        }
    }

    private static func detailText(for tool: ToolActivity, category: ToolCategory) -> String? {
        let args = tool.arguments
        let value: String?
        switch category {
        case .run: value = firstString(args, ["command", "code"]) ?? tool.context
        case .edit, .explore:
            value = firstString(args, ["path", "file", "filepath"]) ?? firstString(args, ["query", "pattern"]) ?? tool.context
        case .search: value = firstString(args, ["query", "search_term"]) ?? tool.context
        case .read, .browse: value = firstURL(args) ?? tool.context
        default: value = tool.context ?? firstString(args, ["question", "goal", "task", "query", "url", "path"])
        }
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func firstString(_ value: JSONValue?, _ keys: [String]) -> String? {
        for key in keys {
            if let text = value?[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { return text }
        }
        return nil
    }

    private static func firstURL(_ value: JSONValue?) -> String? {
        if let url = firstString(value, ["url", "target"]) { return url }
        if let first = value?["urls"]?.arrayValue?.first?.stringValue { return first }
        return nil
    }

    private static func firstURL(in text: String) -> String? {
        text.split(whereSeparator: \.isWhitespace).map(String.init).first { $0.hasPrefix("http://") || $0.hasPrefix("https://") }
    }

    private static func host(of url: String) -> String? {
        guard let host = URL(string: url)?.host(percentEncoded: false), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private static func basename(of path: String) -> String {
        let normalized = path.replacingOccurrences(of: "\\", with: "/").trimmingCharacters(in: .whitespaces)
        return normalized.split(separator: "/").last.map(String.init) ?? normalized
    }

    /// Single line, trimmed, truncated for titles.
    private static func compact(_ text: String, max: Int = 72) -> String {
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let line = firstLine.trimmingCharacters(in: .whitespaces)
        guard line.count > max else { return line }
        return String(line.prefix(max - 1)) + "…"
    }

    private static func humanize(_ name: String) -> String {
        name.replacingOccurrences(of: "_", with: " ")
    }

    private static func lowerFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.lowercased() + text.dropFirst()
    }
}

/// How a tool result maps to a status (shared by history projection and live events).
enum ToolResultClassifier {
    /// Parses stored tool-row text: JSON objects/arrays become structured values, anything else stays text.
    static func parseStoredText(_ text: String) -> JSONValue {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = trimmed.first, first == "{" || first == "[", let parsed = JSONValue.parse(trimmed) { return parsed }
        return .string(text)
    }

    /// Failed when `result.error` is non-empty, `exit_code != 0`, `success`/`ok == false` or `status == "error"`.
    /// An explicit `success`/`ok == true` wins. Plain-text results fail only with an explicit "Error:" prefix.
    static func status(for result: JSONValue?) -> ToolActivity.Status {
        guard let result else { return .succeeded }
        switch result {
        case let .string(text):
            return text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("Error:") ? .failed : .succeeded
        case let .object(object):
            if object["success"]?.boolValue == true || object["ok"]?.boolValue == true { return .succeeded }
            if object["success"]?.boolValue == false || object["ok"]?.boolValue == false { return .failed }
            if object["status"]?.stringValue?.lowercased() == "error" { return .failed }
            if let error = object["error"], hasContent(error) { return .failed }
            if let code = object["exit_code"]?.doubleValue, code != 0 { return .failed }
            return .succeeded
        default:
            return .succeeded
        }
    }

    private static func hasContent(_ value: JSONValue) -> Bool {
        switch value {
        case .null: false
        case let .string(text): !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case let .array(items): !items.isEmpty
        case let .object(object): !object.isEmpty
        case .bool(false): false
        default: true
        }
    }
}
