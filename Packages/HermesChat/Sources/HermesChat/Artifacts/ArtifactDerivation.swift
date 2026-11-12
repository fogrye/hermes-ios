import Foundation
import HermesCore
import HermesMarkdown

/// Derives a chat's artifacts from its transcript: a pure function of the items and the chat's folder, so it runs anywhere
/// and is tested from captured transcripts. What counts, and the evidence behind each kind:
///
/// - **Files**: a successful `write_file` or `patch` (its `resolved_path` / `files_modified`, the diff the gateway stored with
///   it) and a V4A patch's `*** Add/Update/Delete/Move File:` headers. A command's output (`terminal`, `execute_code`) names a
///   file only when a line says it wrote it (`wrote`, `saved`, `created`, `generated`, `exported`, `rendered`) or the command
///   redirects into it (`> path`, `>> path`, `-o path`, `--output path`, `tee path`).
/// - **Media**: `MEDIA:` tags and Markdown images of a reply (Desktop's rule), a tool's `image` / `file_path` / `saved_to`-like
///   result keys when the tool produces files (`image_generate`, `text_to_speech`, …).
/// - **Code and pages**: fenced blocks of a settled reply that are substantial (see `CodeArtifactPolicy`).
/// - **Attachments**: what the user's messages carry.
///
/// Links are not artifacts: a URL a reply mentions is a reference, not something the chat made.
public enum ArtifactDerivation {
    /// Every artifact of `items`. `cwd` is the chat's folder (relative paths resolve against it). `startingTurn` numbers the
    /// first user message of `items` as `startingTurn + 1`. `parse` turns a settled reply into blocks: a caller that already
    /// shows the replies passes its memoized parser, so a reply is never parsed twice.
    public static func derive(
        items: [TranscriptItem],
        cwd: String? = nil,
        startingTurn: Int = 0,
        parse: @escaping (String) -> [MarkdownBlock] = MarkdownParser.parse
    ) -> ArtifactSet {
        var builder = Builder(cwd: cwd, turn: startingTurn, parse: parse)
        for item in items { builder.visit(item) }
        return builder.finish()
    }

    /// The artifacts of one turn: the items from its user message (inclusive) to the next one.
    public static func derive(
        turnItems: ArraySlice<TranscriptItem>,
        turn: Int,
        cwd: String? = nil,
        parse: @escaping (String) -> [MarkdownBlock] = MarkdownParser.parse
    ) -> ArtifactSet {
        derive(items: Array(turnItems), cwd: cwd, startingTurn: max(turn - 1, 0), parse: parse)
    }

    /// Paths as ids and comparisons use them: `/private/tmp/x` (what macOS hosts resolve to) is `/tmp/x`.
    public static func normalized(path: String) -> String {
        for prefix in ["/private/tmp", "/private/var", "/private/etc"] where path == prefix || path.hasPrefix(prefix + "/") {
            return String(path.dropFirst("/private".count))
        }
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// `raw` as an absolute host path: relative to the chat's folder, quotes gone; `nil` when it cannot be resolved (relative
    /// without a folder, `~`). The one rule the derivation and the links that open a file share.
    public static func resolvedPath(_ raw: String, cwd: String?) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = value.first, "\"'`".contains(first), value.last == first, value.count > 1 {
            value = String(value.dropFirst().dropLast())
        }
        if value.hasPrefix("file://") { value = String(value.dropFirst("file://".count)) }
        return PathDetector.resolve(value, cwd: cwd)
    }
}

// MARK: - Builder

private struct Builder {
    let cwd: String?
    var turn: Int
    private let parse: (String) -> [MarkdownBlock]
    private var lastDate: Date?
    private var sequence = 0
    private var index: [String: Int] = [:]
    private var artifacts: [Artifact] = []
    private var turns: [Int: ArtifactTurn] = [:]

    init(cwd: String?, turn: Int, parse: @escaping (String) -> [MarkdownBlock]) {
        self.cwd = cwd
        self.turn = turn
        self.parse = parse
    }

    mutating func finish() -> ArtifactSet {
        ArtifactSet(artifacts: artifacts.sorted { $0.latest.sequence > $1.latest.sequence }, turns: turns)
    }

    // MARK: Items

    mutating func visit(_ item: TranscriptItem) {
        switch item {
        case let .user(message): visit(message)
        case let .assistant(message): visit(message)
        case let .tool(tool): visit(tool)
        case .reasoning, .notice: break
        }
    }

    private mutating func visit(_ message: UserMessage) {
        turn += 1
        if let date = message.timestamp { lastDate = date }
        let firstLine = message.text.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        // The gateway writes some user rows itself (a language-server report after an edit): not what the user said.
        let title = firstLine.hasPrefix("[System note")
            ? "Automatic follow-up"
            : firstLine.isEmpty ? (message.attachments.first?.name ?? "Message \(turn)") : String(firstLine.prefix(90))
        turns[turn] = ArtifactTurn(index: turn, itemID: message.id, title: title, date: message.timestamp)
        if case .failed = message.delivery { return }
        for attachment in message.attachments {
            guard let path = resolve(attachment.path) else { continue }
            addPath(path, kind: .attachment, action: .attached, itemID: message.id, title: attachment.name, date: message.timestamp)
        }
    }

    private mutating func visit(_ message: AssistantMessage) {
        guard !message.isStreaming else { return }
        if let date = message.timestamp { lastDate = date }
        guard !message.text.isEmpty else { return }
        scan(blocks: parse(message.text), itemID: message.id, date: message.timestamp ?? lastDate)
    }

    private mutating func visit(_ tool: ToolActivity) {
        if let date = tool.startedAt { lastDate = date }
        guard tool.status == .succeeded else { return }
        switch tool.name {
        case "write_file": writeFile(tool)
        case "patch": patch(tool)
        default:
            if ToolPresentation.category(of: tool.name) == .run {
                command(tool)
            } else if CodeArtifactPolicy.isProducer(tool.name) {
                producer(tool)
            }
        }
    }

    // MARK: Adding

    private mutating func nextEvent(
        _ action: ArtifactAction,
        itemID: String,
        date: Date?,
        duration: TimeInterval? = nil,
        diff: ArtifactDiff? = nil,
        content: String? = nil
    ) -> ArtifactEvent {
        sequence += 1
        return ArtifactEvent(
            id: "\(itemID)#\(sequence)", action: action, turn: turn, itemID: itemID, date: date, duration: duration, diff: diff,
            content: content, sequence: sequence
        )
    }

    /// A file or a picture at an absolute path: one artifact per path, whatever happened to it.
    private mutating func addPath(
        _ path: String,
        kind: ArtifactKind,
        action: ArtifactAction,
        itemID: String,
        title: String? = nil,
        date: Date?,
        duration: TimeInterval? = nil,
        diff: ArtifactDiff? = nil,
        content: String? = nil
    ) {
        let path = ArtifactDerivation.normalized(path: path)
        let id = "path:\(path)"
        let event = nextEvent(action, itemID: itemID, date: date, duration: duration, diff: diff, content: content)
        if let at = index[id] {
            artifacts[at].events.append(event)
            // A file a tool made outranks a delivery, which outranks something the user sent.
            if Self.rank(kind) > Self.rank(artifacts[at].kind) { artifacts[at].kind = kind }
            return
        }
        index[id] = artifacts.count
        artifacts.append(Artifact(
            id: id, kind: kind, title: title ?? FilePaths.name(of: path), location: .path(path), events: [event]
        ))
    }

    private static func rank(_ kind: ArtifactKind) -> Int {
        switch kind {
        case .file: 3
        case .media: 2
        case .attachment: 1
        case .page, .code: 0
        }
    }

    private mutating func addURL(_ url: String, itemID: String, date: Date?) {
        let id = "url:\(url)"
        let event = nextEvent(.delivered, itemID: itemID, date: date)
        if let at = index[id] {
            artifacts[at].events.append(event)
            return
        }
        let name = URL(string: url).map { $0.lastPathComponent }.flatMap { $0.isEmpty || $0 == "/" ? nil : $0 } ?? url
        index[id] = artifacts.count
        artifacts.append(Artifact(id: id, kind: .media, title: name, location: .url(url), events: [event]))
    }

    /// A delivered file or picture (`MEDIA:` tag, Markdown image, a generating tool's result).
    private mutating func addDelivered(_ value: String, itemID: String, date: Date?) {
        let value = value.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("http://") || value.hasPrefix("https://") {
            addURL(value, itemID: itemID, date: date)
        } else if let path = resolve(value) {
            addPath(path, kind: .media, action: .delivered, itemID: itemID, date: date)
        }
    }

    private mutating func addText(
        id: String, kind: ArtifactKind, title: String, language: String, content: String, itemID: String, date: Date?
    ) {
        if let at = index[id] {
            // The same text again (a repeated block) is not a new version, but it is shown again in this turn.
            let isNewVersion = !artifacts[at].events.contains(where: { $0.content == content })
            artifacts[at].events.append(nextEvent(.shown, itemID: itemID, date: date, content: isNewVersion ? content : nil))
            return
        }
        index[id] = artifacts.count
        artifacts.append(Artifact(
            id: id, kind: kind, title: title, location: .inline, language: language,
            events: [nextEvent(.shown, itemID: itemID, date: date, content: content)]
        ))
    }

    // MARK: Paths

    /// `raw` as an absolute host path: relative to the chat's folder, quotes and a `:line` suffix gone; `nil` when it cannot be
    /// resolved (relative without a folder, `~`).
    private func resolve(_ raw: String) -> String? { ArtifactDerivation.resolvedPath(raw, cwd: cwd) }

    /// The absolute path a tool call reports for `raw`: the server's `resolved_path` / `files_modified` when one matches (it
    /// knows the real working folder), else `raw` resolved against the chat's folder.
    private func reported(_ raw: String, in result: JSONValue?) -> String? {
        let candidates = Self.reportedPaths(in: result)
        if raw.hasPrefix("/") { return resolve(raw) }
        let trimmed = raw.hasPrefix("./") ? String(raw.dropFirst(2)) : raw
        if let match = candidates.first(where: { $0 == raw || $0.hasSuffix("/" + trimmed) }) { return match }
        return resolve(raw)
    }

    private static func reportedPaths(in result: JSONValue?) -> [String] {
        var paths: [String] = []
        if let resolved = result?["resolved_path"]?.stringValue { paths.append(resolved) }
        for entry in result?["files_modified"]?.arrayValue ?? [] {
            if let path = entry.stringValue, !paths.contains(path) { paths.append(path) }
        }
        return paths
    }

    // MARK: Tools

    private mutating func writeFile(_ tool: ToolActivity) {
        guard let raw = tool.arguments?["path"]?.stringValue, let path = reported(raw, in: tool.result) else { return }
        let diff = Self.section(for: path, in: tool.inlineDiff.map(ArtifactDiffText.sections(from:)) ?? [])
        let action: ArtifactAction = diff.map { $0.isCreation ? .created : .edited } ?? .wrote
        addPath(
            path, kind: .file, action: action, itemID: tool.id, date: tool.startedAt ?? lastDate, duration: tool.duration, diff: diff,
            content: tool.arguments?["content"]?.stringValue
        )
    }

    private mutating func patch(_ tool: ToolActivity) {
        if tool.result?["no_change"]?.boolValue == true { return }
        let date = tool.startedAt ?? lastDate
        // The raw diff of the result when there is one, else the rendered one the gateway stored.
        var sections = tool.result?["diff"]?.stringValue.map(ArtifactDiffText.sections(from:)) ?? []
        if sections.isEmpty { sections = tool.inlineDiff.map(ArtifactDiffText.sections(from:)) ?? [] }
        let mode = tool.arguments?["mode"]?.stringValue ?? "replace"
        if mode == "patch", let text = tool.arguments?["patch"]?.stringValue {
            for change in V4A.changes(in: text) {
                guard let path = reported(change.path, in: tool.result) else { continue }
                let diff = Self.section(for: path, in: sections)
                switch change.kind {
                case .add:
                    addPath(path, kind: .file, action: .created, itemID: tool.id, date: date, duration: tool.duration, diff: diff)
                case .update:
                    addPath(path, kind: .file, action: .edited, itemID: tool.id, date: date, duration: tool.duration, diff: diff)
                case .delete:
                    addPath(path, kind: .file, action: .deleted, itemID: tool.id, date: date, duration: tool.duration)
                }
            }
            return
        }
        guard let raw = tool.arguments?["path"]?.stringValue, let path = reported(raw, in: tool.result) else { return }
        addPath(
            path, kind: .file, action: .edited, itemID: tool.id, date: date, duration: tool.duration,
            diff: Self.section(for: path, in: sections)
        )
    }

    /// The part of `sections` that is `path`'s (the only one when the diff names a single file).
    private static func section(for path: String, in sections: [ArtifactDiffText.Section]) -> ArtifactDiff? {
        let wanted = ArtifactDerivation.normalized(path: path)
        let match = sections.first { section in
            let name = ArtifactDerivation.normalized(path: section.path)
            return name == wanted || wanted.hasSuffix("/" + name) || name.hasSuffix("/" + wanted)
        }
        if let match { return match.diff }
        return sections.count == 1 ? sections[0].diff : nil
    }

    /// `terminal` / `execute_code`: files named in the output and files the command redirects into.
    private mutating func command(_ tool: ToolActivity) {
        let date = tool.startedAt ?? lastDate
        let output = Self.outputText(of: tool.result)
        if MediaTags.mightContainTags(output) {
            for value in MediaTags.paths(in: output) { addDelivered(value, itemID: tool.id, date: date) }
        }
        var produced: [String] = []
        for line in output.split(whereSeparator: \.isNewline) where CodeArtifactPolicy.saysWritten(String(line)) {
            for found in PathDetector.paths(in: String(line), cwd: cwd) where !found.isFolder {
                if let path = resolve(found.text), CodeArtifactPolicy.isProducedFile(path), !produced.contains(path) {
                    produced.append(path)
                }
            }
        }
        let text = tool.arguments?["command"]?.stringValue ?? ""
        for target in CodeArtifactPolicy.redirectTargets(in: text) {
            if let path = resolve(target), CodeArtifactPolicy.isProducedFile(path), !produced.contains(path) { produced.append(path) }
        }
        for path in produced {
            addPath(path, kind: .file, action: .produced, itemID: tool.id, date: date, duration: tool.duration)
        }
    }

    private static func outputText(of result: JSONValue?) -> String {
        if let text = result?.stringValue { return text }
        return ["output", "stdout"].compactMap { result?[$0]?.stringValue }.joined(separator: "\n")
    }

    /// A tool that makes files reports them under well-known keys (`image`, `file_path`, `saved_to`, `media_tag`, …).
    private mutating func producer(_ tool: ToolActivity) {
        guard let result = tool.result else { return }
        var values: [String] = []
        func walk(_ value: JSONValue, key: String) {
            switch value {
            case let .string(text):
                if CodeArtifactPolicy.isDeliveryKey(key) { values.append(text) }
            case let .array(items):
                for item in items { walk(item, key: key) }
            case let .object(object):
                for (name, child) in object.sorted(by: { $0.key < $1.key }) { walk(child, key: name) }
            default: break
            }
        }
        walk(result, key: "")
        let date = tool.startedAt ?? lastDate
        if tool.name == "browser_vision" {
            var texts: [String] = []
            func collect(_ value: JSONValue) {
                switch value {
                case let .string(text): texts.append(text)
                case let .array(items): items.forEach(collect)
                case let .object(object): object.values.forEach(collect)
                default: break
                }
            }
            collect(result)
            for text in texts {
                for path in CodeArtifactPolicy.screenshotPaths(in: text) { addDelivered(path, itemID: tool.id, date: date) }
            }
        }
        for value in values {
            if MediaTags.mightContainTags(value) {
                for path in MediaTags.paths(in: value) { addDelivered(path, itemID: tool.id, date: date) }
            } else if CodeArtifactPolicy.looksDelivered(value) {
                addDelivered(value, itemID: tool.id, date: date)
            }
        }
    }

    // MARK: Replies

    private mutating func scan(blocks: [MarkdownBlock], itemID: String, date: Date?) {
        for block in blocks {
            switch block {
            case let .paragraph(text):
                for value in MediaTags.paths(in: text) { addDelivered(value, itemID: itemID, date: date) }
                for target in CodeArtifactPolicy.imageTargets(in: text) { addDelivered(target, itemID: itemID, date: date) }
            case let .codeBlock(language, code):
                if let found = CodeArtifactPolicy.classify(language: language, code: code) {
                    let id = found.isNamed
                        ? "\(found.kind.rawValue):\(found.language):\(CodeArtifactPolicy.slug(found.title))"
                        : "\(found.kind.rawValue):\(CodeArtifactPolicy.hash(found.text))"
                    addText(
                        id: id, kind: found.kind, title: found.title, language: found.language, content: found.text, itemID: itemID,
                        date: date
                    )
                }
            case let .quote(children): scan(blocks: children, itemID: itemID, date: date)
            case let .list(list):
                for item in list.items { scan(blocks: item.blocks, itemID: itemID, date: date) }
            case .heading, .table, .thematicBreak, .directive: break
            }
        }
    }
}

// MARK: - V4A

/// The files a V4A patch touches (`*** Add File: p`, `*** Update File: p`, `*** Delete File: p`, `*** Move File: a -> b`).
private enum V4A {
    struct Change {
        enum Kind { case add, update, delete }
        var kind: Kind
        var path: String
    }

    static func changes(in patch: String) -> [Change] {
        var changes: [Change] = []
        for line in patch.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard text.hasPrefix("***") else { continue }
            let rest = text.dropFirst(3).trimmingCharacters(in: .whitespaces)
            for (word, kind) in [("Add File:", Change.Kind.add), ("Update File:", .update), ("Delete File:", .delete)]
            where rest.hasPrefix(word) {
                let path = rest.dropFirst(word.count).trimmingCharacters(in: .whitespaces)
                if !path.isEmpty { changes.append(Change(kind: kind, path: path)) }
            }
            if rest.hasPrefix("Move File:"), let arrow = rest.range(of: "->") {
                let from = rest[rest.index(rest.startIndex, offsetBy: "Move File:".count)..<arrow.lowerBound]
                    .trimmingCharacters(in: .whitespaces)
                let target = rest[arrow.upperBound...].trimmingCharacters(in: .whitespaces)
                if !from.isEmpty { changes.append(Change(kind: .delete, path: from)) }
                if !target.isEmpty { changes.append(Change(kind: .add, path: target)) }
            }
        }
        return changes
    }
}
