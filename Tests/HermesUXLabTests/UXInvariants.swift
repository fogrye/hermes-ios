// swiftlint:disable line_length - the lab's scenarios carry one-sentence findings with interpolated frames
import XCTest

/// The invariants every scenario can ask for. Each records a finding (never stops the scenario). The ones that need the
/// screen's state read one snapshot (`tree()`); the ones that compare with the server go through the host bridge.
extension UXCase {
    // MARK: Alive and responsive

    func checkAlive(_ when: String) {
        if app.state != .runningForeground {
            finding("alive", "\(when): the app is not in the foreground (state \(stateName)): it crashed or was terminated")
        }
    }

    var stateName: String {
        switch app.state {
        case .notRunning: "not running"
        case .runningBackgroundSuspended: "background suspended"
        case .runningBackground: "background"
        case .runningForeground: "foreground"
        default: "unknown"
        }
    }

    /// The main thread answers: a tiny query (the window's frame) comes back within a second. XCUI waits for the app to be idle
    /// first, so a main thread that is blocked (a hang) or a screen that never settles shows as a slow answer. The answer takes
    /// about 10 ms on an idle Mac, also while a huge reply streams; a CI runner stalls the whole simulator for a second or two
    /// now and then (a 2 s answer in a run whose lab step took 3 h). So up to five tries, half a second apart, end at the first
    /// one within `limit`; every try is noted. An app that never gets there is a finding.
    ///
    /// A single answer slower than `freeze` may be the app hanging or the runner stalling (8 s after foregrounding on a runner
    /// where pressing Home took 7 s, and no hang in the app's log), so a control that does not involve the app is timed right
    /// away (`FreezeVerdict`), and the app once more after it.
    func checkResponsive(_ when: String, limit: TimeInterval = 1.0, freeze: TimeInterval = 3.0) {
        guard app.state == .runningForeground else { return }
        func list(_ times: [TimeInterval]) -> String { times.map { String(format: "%.2f", $0) }.joined(separator: ", ") }
        var answers = [appAnswer()]
        var index = 0
        var frozen = false
        var runnerStalled = false
        while index < min(answers.count, 5) {
            if answers[index] > freeze {
                let control = controlAnswers()
                if answers.count == index + 1 { answers.append(appAnswer()) }
                let verdict = FreezeVerdict(control: control, next: answers[index + 1], limit: limit)
                let seen = "\(when): an answer took \(list([answers[index]])) s, then springboard and the host bridge \(list(control)) s, "
                    + "then the app \(list([answers[index + 1]])) s"
                note("freeze \(seen): \(verdict)")
                switch verdict {
                case .appFrozen:
                    frozen = true
                case .runnerStalled:
                    runnerStalled = true
                    harnessError("\(seen): the runner itself is slow")
                case .inconclusive:
                    // Over before the control could tell. Once is left to the retry; in both attempts it is the app's.
                    let marker = "stall-inconclusive"
                    if FileManager.default.fileExists(atPath: "\(dir).attempt-1/\(marker)") {
                        finding("responsive", "\(seen): a freeze that was over before the control, in this attempt and the one before it")
                    } else {
                        FileManager.default.createFile(atPath: "\(dir)/\(marker)", contents: Data(seen.utf8))
                        harnessError("\(seen): the stall was over before the control could tell whose it was")
                    }
                }
            } else if answers[index] > limit, answers.count == index + 1, answers.count < 5 {
                pause(0.5)
                answers.append(appAnswer())
            }
            index += 1
        }
        note("responsive \(when): \(list(answers)) s (limit \(limit) s, freeze \(freeze) s)")
        if frozen || (!runnerStalled && (answers.last ?? 0) > limit) {
            finding("responsive", "\(when): the app took \(list(answers)) s to answer a trivial query (hang or never idle)")
        }
    }

    private func appAnswer() -> TimeInterval {
        if let answerProbe { return answerProbe() }
        return seconds { _ = app.windows.firstMatch.frame }
    }

    /// The same query of an app that is not ours, and a round trip to the host.
    private func controlAnswers() -> [TimeInterval] {
        if let controlProbe { return controlProbe() }
        return [seconds { _ = springboard.windows.firstMatch.frame }, seconds { UXHost.call("ping") }]
    }

    private func seconds(_ work: () -> Void) -> TimeInterval {
        let start = Date()
        work()
        return Date().timeIntervalSince(start)
    }

    // MARK: Layout

    /// Key controls do not overlap one another, stay inside the window, clear the status bar / Dynamic Island, the home
    /// indicator and the side cut-outs, and the header title sits between the back button and the buttons on its right.
    func checkLayout(_ when: String, tree given: UXTree? = nil) {
        guard let tree = given ?? tree() else { return finding("layout", "\(when): the accessibility tree could not be read") }
        let w = tree.window
        guard !w.isEmpty else { return }
        let landscape = w.width > w.height
        let controls = [
            "composer.text", "composer.attach", "composer.model", "composer.send", "composer.stop",
            "composer.dictate", "chat.scrollToBottom", "chat.title", "chat.context", "chat.menu", "BackButton",
        ]
        let present = controls.compactMap { id in tree.first(id).map { (id, $0, tree.clipped($0)) } }.filter { tree.visible($0.1) && !$0.2.isEmpty }
        // Pairs that must never intersect (the composer's pieces are laid side by side; the jump button floats above it).
        for i in 0..<present.count {
            for j in (i + 1)..<present.count {
                let a = present[i], b = present[j]
                // The text view spans the composer's top row only; the buttons live below it, so they never meet.
                let overlap = a.2.intersection(b.2)
                if overlap.width > 2, overlap.height > 2 {
                    finding("overlap", "\(when): \(a.0) \(fmt(a.2)) overlaps \(b.0) \(fmt(b.2))")
                }
            }
        }
        // Header: the title between the back button and the trailing buttons.
        if let title = tree.first("chat.title"), tree.visible(title) {
            if let back = tree.first("BackButton"), title.frame.minX < back.frame.maxX - 1 {
                finding("header", "\(when): the title starts at \(Int(title.frame.minX)) under the back button (ends \(Int(back.frame.maxX)))")
            }
            let trailing = ["chat.context", "chat.menu"].compactMap { tree.first($0) }.filter { tree.visible($0) }.map(\.frame.minX)
            if let edge = trailing.min(), title.frame.maxX > edge + 1 {
                finding("header", "\(when): the title ends at \(Int(title.frame.maxX)), past the buttons that start at \(Int(edge)): it runs under them")
            }
            // The status line (the title's own subtitle) stays inside the title view.
            for child in tree.descendants(of: title) where child.type == .staticText && child.frame.width > 0 && child.frame.height > 0 {
                if child.frame.maxX > title.frame.maxX + 2 || child.frame.minX < title.frame.minX - 2 {
                    finding("header", "\(when): the title's text '\(child.label.prefix(30))' \(fmt(child.frame)) leaves the title view \(fmt(title.frame))")
                    break
                }
            }
        }
        // Safe areas: nothing key under the status bar / island, the home indicator or the side cut-outs.
        let top: CGFloat = landscape ? 0 : 44
        let bottomReserve: CGFloat = landscape ? 14 : 24
        // Only the Dynamic Island side has a side inset: the left in landscapeLeft, the right in landscapeRight.
        let orientation: UIDeviceOrientation = landscape ? XCUIDevice.shared.orientation : .portrait
        let left: CGFloat = orientation == .landscapeLeft ? 48 : 0
        let right: CGFloat = orientation == .landscapeRight ? 48 : 0
        // The navigation bar's own Back button is placed by UIKit (x 38 on the island side in landscape, off the island's band
        // in the middle of the short edge): a uniform side inset is not a rule for it.
        for (id, _, f) in present where id != "BackButton" {
            if f.minY < top - 0.5 || f.maxY > w.height - bottomReserve + 0.5 || f.minX < left - 0.5 || f.maxX > w.width - right + 0.5 {
                finding("safe-area", "\(when): \(id) \(fmt(f)) is under the status bar, the home indicator or a cut-out (window \(fmt(w)))")
            }
        }
    }

    /// The keyboard never covers the focused composer field.
    func checkKeyboard(_ when: String) {
        let keyboard = app.keyboards.firstMatch
        guard keyboard.exists else { return }
        // The keyboard's frame is its destination while it still slides in, and the composer follows it: give the pair up to
        // three seconds to meet before judging.
        var covered: [String] = []
        for _ in 0..<12 {
            guard let tree = tree(), let field = tree.first("composer.text") else { return }
            let top = keyboard.frame.minY
            guard top < tree.window.height - 20 else { return }  // not on screen (a hardware keyboard)
            covered = []
            if field.frame.maxY > top + 1 {
                covered.append("the composer field (bottom \(Int(field.frame.maxY))) is under the keyboard (top \(Int(top)))")
            }
            for id in ["composer.stop", "composer.send"] {
                if let button = tree.first(id), button.frame.maxY > top + 1 {
                    covered.append("\(id) (bottom \(Int(button.frame.maxY))) is under the keyboard (top \(Int(top)))")
                }
            }
            if covered.isEmpty { return }
            pause(0.25)
        }
        for detail in covered { finding("keyboard", "\(when): \(detail)") }
    }

    func fmt(_ r: CGRect) -> String { "{\(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height))}" }

    // MARK: State

    /// The chat is idle: no stop button, no status line or indicator, no "working" in the header, no steering / queued badge, no
    /// queue strip. `allowStopped` lets the "Stopped" notice stay (right after a stop).
    func checkIdle(_ when: String, allowStopped: Bool = true, allowQueue: Bool = false, tree given: UXTree? = nil) {
        guard let tree = given ?? tree() else { return finding("idle", "\(when): the accessibility tree could not be read") }
        var stale: [String] = []
        if tree.exists("composer.stop") { stale.append("the Stop button is still the primary action") }
        if tree.exists("chat.status") { stale.append("the status line (chat.status) is still there") }
        if tree.exists("chat.status.indicator") { stale.append("the working indicator is still there") }
        if tree.exists("chat.delivery.steering") { stale.append("a message still says Steering…") }
        if !allowQueue, tree.exists("chat.delivery.queued") || tree.exists("composer.queue") { stale.append("a queued badge / strip is still there") }
        if let state = tree.first("chat.header.state") {
            let label = state.label.lowercased()
            for word in ["working", "waiting for you", "connecting", "offline", "sign-in required"] where label.contains(word) {
                stale.append("the header still says '\(word)' (\(state.label))")
            }
        }
        if !allowStopped, tree.exists("chat.reply.stopped") { stale.append("a \"Response stopped\" caption is still there") }
        if !stale.isEmpty { finding("stale", "\(when): " + stale.joined(separator: "; ")) }
    }

    /// No row is shown twice: the same row id, the same bubble at the same place, a second Stopped / error notice, a local
    /// (unconfirmed) row that outlived its confirmation. `unique` lists texts that each must appear once among the user bubbles.
    func checkNoDuplicates(_ when: String, unique: [String] = [], stops: Int = 1, tree given: UXTree? = nil) {
        guard let tree = given ?? tree() else { return }
        var seen = Set<String>()
        for cell in tree.nodes where cell.type == .cell && cell.id.hasPrefix("transcript.row.") {
            if !seen.insert(cell.id).inserted { finding("duplicate", "\(when): the row \(cell.id) is in the transcript twice") }
        }
        // An identifier sits on a notice and on its text: count the rows that carry it, not the nodes.
        func rowsWith(_ id: String) -> Int { Set(tree.all(id).map { $0.row ?? "\($0.frame)" }).count }
        for id in ["chat.status", "chat.notice.error"] where rowsWith(id) > 1 {
            finding("duplicate", "\(when): \(rowsWith(id)) × \(id)")
        }
        let stopped = rowsWith("chat.reply.stopped")
        if stopped > stops { finding("duplicate", "\(when): \(stopped) \"Response stopped\" captions for \(stops) stop(s)") }
        let bubbles = tree.userBubbles
        for text in unique {
            let hits = bubbles.filter { $0.text.contains(text) }
            if hits.count > 1 { finding("duplicate", "\(when): the message '\(text.prefix(40))' is shown \(hits.count) times (rows \(hits.map(\.row)))") }
        }
        // Two consecutive identical assistant blocks in different rows are a doubled reply.
        let blocks = tree.assistantBlocks
        for i in 1..<max(blocks.count, 1) where blocks[i].text.count > 30 && blocks[i].text == blocks[i - 1].text && blocks[i].row != blocks[i - 1].row {
            finding("duplicate", "\(when): two consecutive reply blocks read '\(blocks[i].text.prefix(40))…' (\(blocks[i - 1].row), \(blocks[i].row))")
        }
    }

    /// The transcript the user sees ends with what the server stored: every user bubble on screen equals the stored user
    /// messages' suffix, and the newest reply block is part of the newest stored reply. Reads the REST history through the host.
    func checkMatchesServer(_ chat: UXChat, _ when: String, tree given: UXTree? = nil) {
        guard let tree = given ?? tree() else { return }
        let rows = serverHistory(chat)
        guard !rows.isEmpty else { return finding("server-match", "\(when): the server has no stored rows for \(chat.title)") }
        // Backend-authored rows ("[System: The previous response was cut off by a network error …]", a steer's wrapper, the
        // "[System note: Your previous turn was interrupted mid-run …]" a restarted gateway writes before the first turn) are
        // stored as user rows but are notes in the app (`auto_continue` is "Resumed interrupted turn"), never bubbles.
        let stored = rows.filter {
            $0.role == "user" && !$0.text.contains("[OUT-OF-BAND USER MESSAGE") && !$0.text.hasPrefix("[System:") && !$0.text.hasPrefix("[System note: Your previous turn")
        }.map { squash($0.text) }
        let shown = tree.userBubbles.map { squash($0.text) }.filter { !$0.isEmpty }
        // Bubbles of the visible window must be a contiguous run of the stored list (older ones are scrolled away).
        if !shown.isEmpty, !stored.isEmpty {
            let k = shown.count
            var found = false
            if k <= stored.count { for start in 0...(stored.count - k) where Array(stored[start..<(start + k)]).elementsEqual(shown, by: bubbleMatches) { found = true } }
            if !found { finding("server-match", "\(when): the user messages on screen \(shown.map { String($0.prefix(24)) }) are not in the server's history \(stored.suffix(k + 1).map { String($0.prefix(24)) })") }
        }
        // The newest reply is compared only while the reader is at the end (the jump button is not showing): scrolled up, the last
        // block on screen is not the newest.
        let atEnd = !(tree.first("chat.scrollToBottom").map { tree.visible($0) } ?? false)
        if atEnd, let lastReply = rows.last(where: { $0.role == "assistant" && !$0.text.isEmpty })?.text,
           let block = tree.assistantBlocks.last, block.text.count > 12 {
            let hay = alnum(lastReply), needle = alnum(block.text)
            if !needle.isEmpty, !hay.contains(String(needle.prefix(60))) {
                finding("server-match", "\(when): the newest reply block on screen ('\(block.text.prefix(40))…') is not in the server's newest reply ('\(lastReply.prefix(40))…')")
            }
        }
    }

    private func bubbleMatches(_ stored: String, _ shown: String) -> Bool {
        // A bubble that folds a long text ends in an ellipsis or a fade: compare the common prefix.
        if stored == shown { return true }
        let n = min(stored.count, shown.count, 200)
        return n > 0 && stored.prefix(n) == shown.prefix(n)
    }

    func squash(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    func alnum(_ text: String) -> String { String(text.lowercased().filter { $0.isLetter || $0.isNumber }) }

    // MARK: First paint

    /// Frames of the listed elements while a screen settles: sampled right after `trigger` until `over` seconds have passed.
    /// An element must not move or resize between its first sighting and the settled frame (the first-paint rule).
    func checkFirstPaint(_ ids: [String], when: String, over: TimeInterval = 2.0, trigger: () -> Void) {
        var first: [String: CGRect] = [:]
        var last: [String: CGRect] = [:]
        trigger()
        let end = Date().addingTimeInterval(over)
        while Date() < end {
            if let tree = tree() {
                for id in ids {
                    if let node = tree.first(id), tree.visible(node) {
                        if first[id] == nil { first[id] = node.frame }
                        last[id] = node.frame
                    }
                }
            }
        }
        for id in ids {
            guard let a = first[id], let b = last[id] else { continue }
            let delta = max(abs(a.minX - b.minX), abs(a.minY - b.minY), abs(a.width - b.width), abs(a.height - b.height))
            if delta > 1.5 { finding("first-paint", "\(when): \(id) was first seen at \(fmt(a)) and settled at \(fmt(b)) (moved/resized \(Int(delta)) pt)") }
        }
    }

    /// The whole basic set, for a settled chat screen.
    func checkChatScreen(_ when: String) {
        checkAlive(when)
        checkResponsive(when)
        guard let tree = tree() else { return }
        checkLayout(when, tree: tree)
        checkNoDuplicates(when, tree: tree)
    }

    /// Everything a settled chat owes, judged on one snapshot: idle, the basic invariants, no duplicates (each text of
    /// `unique` once) and the server's history.
    func checkSettledScreen(_ chat: UXChat, _ when: String, unique: [String] = [], allowQueue: Bool = false) {
        checkAlive(when)
        checkResponsive(when)
        let tree = tree()
        checkIdle(when, allowQueue: allowQueue, tree: tree)
        guard let tree else { return }
        checkLayout(when, tree: tree)
        checkNoDuplicates(when, unique: unique, tree: tree)
        checkMatchesServer(chat, when, tree: tree)
    }
}

/// Whose stall a too-slow answer was, from the control timed right after it and the app's next answer.
enum FreezeVerdict {
    /// The control is fast and the app is still slow.
    case appFrozen
    /// The control is slow too.
    case runnerStalled
    /// Both are fast again: the stall was over before the control.
    case inconclusive

    init(control: [TimeInterval], next: TimeInterval, limit: TimeInterval) {
        if control.contains(where: { $0 > limit }) {
            self = .runnerStalled
        } else {
            self = next > limit ? .appFrozen : .inconclusive
        }
    }
}

// MARK: Accessibility

extension UXCase {
    /// Every button of the app's own chrome has a spoken label and a tap target of at least 36 pt (HIG asks 44; the system's own
    /// bar buttons are 36–38 pt tall, so below that is the app's choice).
    func checkA11yTargets(_ when: String) {
        guard let tree = tree() else { return }
        let own = ["composer.", "chat.scrollToBottom", "approval.", "chat.turn.", "clarify.", "BackButton", "chat.menu", "chat.context", "model.done"]
        for node in tree.nodes where node.type == .button && tree.visible(node) && own.contains(where: { node.id.hasPrefix($0) }) {
            if node.label.isEmpty { finding("a11y", "\(when): the button \(node.id) has no accessibility label") }
            if node.frame.width >= 10, node.frame.width < 36 || node.frame.height < 36 {
                finding("tap-target", "\(when): \(node.id) is \(Int(node.frame.width))×\(Int(node.frame.height)) pt, under the 44 pt a thumb needs (36 pt at the very least)")
            }
        }
    }
}
// swiftlint:enable line_length
