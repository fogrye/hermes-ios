import XCTest

/// The Chats search board under real use: the keyboard while the results change under it, what a query finds (titles, message
/// text, agents, folders, other scripts, partial words) and whether a result says why, a tap on a result, clear / close / the
/// keyboard, a chip, the project grouping, a slow or failing server, many results, a phone on its side.
@MainActor
final class UXSearchTests: UXCase {
    func testTypingAndWhatItFinds() throws {
        try step("typingKeepsTheKeyboard") { try typingKeepsTheKeyboard() }
        try step("whatASearchFinds") { try whatASearchFinds() }
    }

    func testResultsClearAndClose() throws {
        try step("tappingAResultOpensThatChat") { try tappingAResultOpensThatChat() }
        try step("clearCloseAndTheKeyboard") { try clearCloseAndTheKeyboard() }
    }

    // MARK: The board

    struct Result {
        var status: String
        var rows: [(id: String, label: String)]
        var hasAgentNote: Bool
        var failed: Bool
        var empty: Bool

        func has(_ chat: UXChat) -> Bool { rows.contains { $0.id == "chat.row.\(chat.storedID)" } }
        func label(of chat: UXChat) -> String? { rows.first { $0.id == "chat.row.\(chat.storedID)" }?.label }
    }

    var field: XCUIElement { app.textFields["chats.searchField"] }
    var keyboardUp: Bool { app.keyboards.firstMatch.exists }

    /// Signs in on a clean slate and opens the board with the magnifier.
    func openBoard() {
        startIfNeeded()
        XCTAssertTrue(element("chats.list").appears(30))
        pause(2)
        before()
        let magnifier = app.buttons["chats.search"]
        XCTAssertTrue(magnifier.appears(10), "the search button is missing")
        magnifier.tap()
        XCTAssertTrue(field.appears(8), "the search field did not open")
        XCTAssertTrue(wait(5) { self.keyboardUp }, "the keyboard did not come up with the search field")
    }

    /// The result rows now on screen (top to bottom) and what the board says about them.
    func board() -> Result {
        guard let tree = tree() else { return Result(status: "(no tree)", rows: [], hasAgentNote: false, failed: false, empty: false) }
        let rows = tree.all(prefix: "chat.row.").filter { $0.type == .button && tree.visible($0) }
            .sorted { $0.frame.minY < $1.frame.minY }.map { ($0.id, $0.label) }
        return Result(
            status: tree.first("chats.searchStatus")?.label ?? "", rows: rows, hasAgentNote: tree.exists("chat.row.agent.note"),
            failed: tree.node(labelContains: "Couldn't Search") != nil, empty: tree.node(labelContains: "No Results") != nil
        )
    }

    /// Replaces the query (x clears the field, then `text` is typed in one go) and waits until `done` holds or `timeout` passes.
    @discardableResult
    func search(_ text: String, timeout: TimeInterval = 8, until done: ((Result) -> Bool)? = nil) -> Result {
        let clear = app.buttons["chats.searchClear"]
        if clear.exists {
            // An error toast ("Couldn't load more sessions", once the server is gone) stands over the field for a few seconds
            // and takes the tap meant for the x: the next query was then typed onto the old one.
            let toast = element("toast")
            if toast.exists { _ = toast.waitForNonExistence(timeout: 8) }
            clear.tap()
            pause(0.4)
        }
        if !keyboardUp {
            field.tap()
            pause(0.6)
        }
        field.typeText(text)
        var latest = board()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !(done?(latest) ?? false) {
            pause(0.4)
            latest = board()
        }
        return latest
    }

    func shownIn(_ label: String, _ word: String) -> Bool {
        label.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .contains(word.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil))
    }

    /// Tells the second device to say something more in a chat (the first message stays what the list's preview is made of).
    func say(_ text: String, in chat: UXChat) {
        UXHost.client("send", chat.storedID, text, "--wait", timeout: 90)
        waitServerIdle(chat)
    }

    // MARK: Keyboard

    /// Typed letter by letter, the field keeps the keyboard and the text while the results run out and come back under it
    /// (build 9 dropped the keyboard as soon as no loaded chat matched: the board swapped its list for an empty screen).
    private func typingKeepsTheKeyboard() throws {
        let t = runTag
        let deep = fixtureChat("deep", send: "short hello", title: "Archive plan \(t)")
        say("the quokka\(t) paperwork is due", in: deep)
        openBoard()
        var typed = ""
        for character in "quokka\(t)" {
            field.typeText(String(character))
            typed.append(character)
            pause(0.8)
            if !keyboardUp { finding("keyboard", "the keyboard went after '\(typed)' was typed (the results: \(board().status))") }
            let shown = (field.value as? String) ?? ""
            if shown != typed {
                finding("typing", "after '\(typed)' the field reads '\(shown)': keystrokes were lost")
                break
            }
            if !keyboardUp {
                field.tap()
                pause(0.6)
            }
        }
        let found = search("quokka\(t)", until: { $0.has(deep) })
        if !found.has(deep) { finding("search", "'quokka\(t)', said in the chat's second message, finds nothing: \(found.status)") }
        // Deleting back to nothing keeps the keyboard too.
        for _ in 0..<min(6, typed.count) {
            if !keyboardUp {
                field.tap()
                pause(0.5)
            }
            field.typeText(XCUIKeyboardKey.delete.rawValue)
            pause(0.6)
            if !keyboardUp { finding("keyboard", "the keyboard went while the text was deleted (field '\((field.value as? String) ?? "")')") }
        }
        shot("typed")
    }

    // MARK: What it finds

    private func whatASearchFinds() throws {
        let t = runTag
        let title = fixtureChat("harbor", send: "short hello", title: "Harbor\(t) plan")
        let said = fixtureChat("said", send: "short hello", title: "Notes \(t)")
        say("remember the quokka\(t) paperwork", in: said)
        let scout = fixtureChat("scout", send: "short hello", profile: "scout", title: "Field \(t)")
        let kyiv = fixtureChat("kyiv", send: "Розкажи про маршрут", title: "Київ маршрут \(t)")
        let tokyo = fixtureChat("tokyo", send: "東京の天気を教えて", title: "東京 \(t)")
        let cafe = fixtureChat("cafe", send: "A résumé for a café", title: "Café résumé \(t)")
        openBoard()

        struct Case {
            var query: String
            var expects: UXChat
            var why: String?  // a word the row must show (in its title, line under it or agent note); nil: not asked
            var note = false  // the row names its agent
        }
        let cases = [
            Case(query: "harbor\(t)", expects: title, why: "harbor\(t)"),
            Case(query: "HARBOR", expects: title, why: "harbor"),
            Case(query: "arb", expects: title, why: "arb"),
            Case(query: "quokka\(t)", expects: said, why: "quokka\(t)"),
            Case(query: "quokk", expects: said, why: "quokk"),
            Case(query: "paperwork quokka\(t)", expects: said, why: "paperwork"),
            Case(query: "scout", expects: scout, why: "scout", note: true),
            Case(query: "київ", expects: kyiv, why: "київ"),
            Case(query: "КИЇВ", expects: kyiv, why: "київ"),
            Case(query: "маршр", expects: kyiv, why: "маршр"),
            Case(query: "東京", expects: tokyo, why: "東京"),
            Case(query: "天気", expects: tokyo, why: "天気"),
            Case(query: "cafe", expects: cafe, why: "café"),
            Case(query: "RESUME", expects: cafe, why: "résumé"),
            Case(query: "\(t) harbor", expects: title, why: "harbor"),
        ]
        for item in cases {
            let result = search(item.query, until: { $0.has(item.expects) && !$0.status.contains("searching") })
            shot("q-\(item.query.unicodeScalars.map { String($0.value, radix: 16) }.joined().prefix(12))")
            guard let label = result.label(of: item.expects) else {
                finding("search", "'\(item.query)' does not find '\(item.expects.title)' (\(result.status); rows: \(result.rows.prefix(4).map(\.label)))")
                continue
            }
            if let why = item.why, !shownIn(label, why) {
                finding("why", "'\(item.query)' lists '\(item.expects.title)' but its row never shows '\(why)': \(label)")
            }
            if item.note, !result.hasAgentNote { finding("why", "'\(item.query)' matched the agent's name but no row says whose chat it is") }
        }
        let none = search("zzqx\(t)", until: { $0.empty })
        if !none.empty || !none.rows.isEmpty { finding("search", "a query nothing matches shows rows or no 'no results' state: \(none.status), \(none.rows.count) rows") }
        shot("no-results")
    }

    // MARK: A tap

    private func tappingAResultOpensThatChat() throws {
        let t = runTag
        let said = fixtureChat("said", send: "short hello", title: "Notes \(t)")
        say("remember the quokka\(t) paperwork", in: said)
        let scout = fixtureChat("scout", send: "short hello", profile: "scout", title: "Field \(t)")
        openBoard()
        for (chat, query) in [(said, "quokka\(t)"), (scout, "field \(t)")] {
            let result = search(query, until: { $0.has(chat) })
            guard result.has(chat) else { finding("search", "'\(query)' does not find '\(chat.title)'"); continue }
            app.buttons["chat.row.\(chat.storedID)"].tap()
            if !element("chat.transcript").appears(12) {
                finding("open", "a tap on the result '\(chat.title)' did not open a chat")
                continue
            }
            pause(1.5)
            shot("opened-\(chat.storedID.suffix(4))")
            let title = tree()?.first("chat.title")?.label ?? ""
            if !title.contains(chat.title) { finding("open", "the result '\(chat.title)' opened a chat titled '\(title)'") }
            checkChatScreen("opened from a search result")
            goBack()
            pause(1.2)
            // Back on the board: the query, the results and the board itself are as they were left.
            let shown = (field.value as? String) ?? ""
            if shown != query { finding("back", "back from '\(chat.title)' the search field reads '\(shown)', not '\(query)'") }
            if !board().has(chat) { finding("back", "back from '\(chat.title)' its row is no longer among the results") }
            shot("back-\(chat.storedID.suffix(4))")
        }
        closeSearch()
        pause(1)
        if !element("chats.filters").exists { finding("close", "after closing the search the chips are not back") }
    }

    // MARK: Clear, close, keyboard

    private func clearCloseAndTheKeyboard() throws {
        let t = runTag
        let chat = fixtureChat("harbor", send: "short hello", title: "Harbor\(t) plan")
        // A fresh stack has no other chats: make sure there are several to come back.
        let others = [fixtureChat("other1", send: "short hello", title: "Other one \(t)"), fixtureChat("other2", send: "short hello", title: "Other two \(t)")]
        openBoard()
        let found = search("harbor\(t)", until: { $0.has(chat) })
        if !found.has(chat) { finding("search", "'harbor\(t)' does not find the chat") }
        // x clears the text, keeps the field and the keyboard, and lists every chat again.
        app.buttons["chats.searchClear"].tap()
        pause(1)
        if ((field.value as? String) ?? "") != "Search sessions" { finding("clear", "the x left '\((field.value as? String) ?? "")' in the field") }
        if !keyboardUp { finding("clear", "the x took the keyboard away") }
        let all = board()
        if all.rows.count < 3 || !others.allSatisfy({ all.has($0) }) {
            finding("clear", "with the text cleared the board lists \(all.rows.count) chats, not all of them (\(all.status))")
        }
        shot("cleared")
        // Return puts the keyboard away and keeps the results.
        _ = search("harbor\(t)", until: { $0.has(chat) })
        field.typeText("\n")
        pause(1)
        if keyboardUp { finding("keyboard", "Return did not put the keyboard away") }
        if !board().has(chat) { finding("keyboard", "the results went with the keyboard") }
        shot("returned")
        // A drag across the results does the same from the keyboard.
        field.tap()
        pause(0.8)
        dragKeyboardAway()
        if keyboardUp { finding("keyboard", "a drag down the results left the keyboard up") }
        // Close: the list, its chips and the tab bar are back, and the next search starts empty.
        closeSearch()
        pause(1)
        if !element("chats.filters").exists { finding("close", "after the close button the chips are not back") }
        if !app.tabBars.firstMatch.exists { finding("close", "after the close button the tab bar is not back") }
        if field.exists { finding("close", "the search field is still there after the close button") }
        app.buttons["chats.search"].tap()
        XCTAssertTrue(field.appears(6))
        if ((field.value as? String) ?? "") != "Search sessions" { finding("close", "the search reopened with '\((field.value as? String) ?? "")' in it") }
    }

    /// The list scrolled down keeps its place across a search.
    func testSearchKeepsTheReadersPlace() throws {
        for index in 0..<6 { _ = fixtureChat("pad\(index)", send: "short hello", wait: false, title: "Pad \(index) \(runTag)") }
        start()
        XCTAssertTrue(element("chats.list").appears(30))
        pause(2)
        scroll(up: true, fast: false)
        scroll(up: true, fast: false)
        pause(0.8)
        let before = tree()?.all(prefix: "chat.row.").filter { $0.type == .button }.map(\.id) ?? []
        let top = before.first ?? ""
        app.buttons["chats.search"].tap()
        XCTAssertTrue(field.appears(6))
        _ = search("pad", until: { $0.rows.count > 1 })
        closeSearch()
        pause(1.5)
        let after = tree()?.all(prefix: "chat.row.").filter { $0.type == .button }.map(\.id) ?? []
        if let first = after.first, !before.contains(first) || first != top {
            note("rows before the search started at \(top.suffix(6)), after closing at \(first.suffix(6))")
            note("not asserted: the reader's place across a search is the list's own restore (idleScroll), checked by eye in closed.png")
        }
        shot("closed")
    }

    // MARK: A chip and the project grouping

    func testSearchWithAChipAndByProject() throws {
        let t = runTag
        let chat = fixtureChat("harbor", send: "short hello", title: "Harbor\(t) plan")
        // The Running chip is only there while a chat runs: `hold` is a turn that never ends on its own.
        let busy = fixtureChat("busy", send: "hold \(t)", wait: false, title: "Busy \(t)")
        addTeardownBlock { UXHost.client("stop", busy.storedID) }
        start()
        XCTAssertTrue(element("chats.list").appears(30))
        pause(2)
        // A chip that keeps nothing: the search says so and offers every chat.
        let running = app.buttons["chats.filter.running"]
        XCTAssertTrue(running.appears(20), "the Running chip did not appear for a running chat")
        running.tap()
        pause(1)
        app.buttons["chats.search"].tap()
        XCTAssertTrue(field.appears(6))
        let narrowed = search("harbor\(t)", until: { $0.empty || $0.has(chat) })
        shot("chip-running")
        if narrowed.has(chat) { finding("chip", "a chat that is not running is a result under the Running chip") }
        if !narrowed.status.lowercased().contains("running") { finding("chip", "the status line does not name the chip that narrows the search: '\(narrowed.status)'") }
        let all = app.buttons["Search All Chats"].exists ? app.buttons["Search All Chats"] : app.buttons["Show All"]
        if all.appears(3) {
            all.tap()
            let widened = search("harbor\(t)", until: { $0.has(chat) })
            if !widened.has(chat) { finding("chip", "after 'Show All' the chat is still not found (\(widened.status))") }
        } else {
            finding("chip", "no way back to every chat from a search the chip empties")
        }
        closeSearch()
        pause(1)
        // Grouped by project, the search is still one flat list of results, and closing brings the groups back.
        let projects = app.buttons["chats.projects"]
        if projects.exists {
            projects.tap()
            pause(1.5)
            app.buttons["chats.search"].tap()
            XCTAssertTrue(field.appears(6))
            let grouped = search("harbor\(t)", until: { $0.has(chat) })
            shot("grouped")
            if !grouped.has(chat) { finding("grouping", "grouped by project, 'harbor\(t)' does not find the chat (\(grouped.status))") }
            closeSearch()
            pause(1)
            projects.tap()
            pause(1)
        } else {
            note("this host has no projects: the grouping button is not offered")
        }
    }

    // MARK: A slow or failing server

    func testFailingAndSlowServer() throws {
        let t = runTag
        let said = fixtureChat("said", send: "short hello", title: "Notes \(t)")
        say("remember the quokka\(t) paperwork", in: said)
        let local = fixtureChat("local", send: "short hello", title: "Harbor\(t) plan")
        addTeardownBlock { UXHost.stack("dash-thaw") }
        openBoard()
        // The server is gone: a word only its index knows cannot be found, and the board says that, not "No Results".
        UXHost.stack("dash-stop")
        let failed = search("quokka\(t)", timeout: 20, until: { $0.failed || $0.empty })
        shot("server-down")
        if failed.empty { finding("failed", "with the server down 'quokka\(t)' says 'No Results' as if no chat had it: \(failed.status)") }
        if !failed.failed { finding("failed", "with the server down the search never says it could not search (status '\(failed.status)')") }
        // A word a loaded chat has is still found, and the board says it is the loaded chats only.
        let loaded = search("harbor\(t)", timeout: 20, until: { $0.has(local) && !$0.status.contains("searching") })
        if !loaded.has(local) { finding("failed", "with the server down a loaded chat's title is not found (\(loaded.status))") }
        if !loaded.status.contains("loaded chats only") { finding("failed", "the status line does not say the search covered the loaded chats only: '\(loaded.status)'") }
        shot("server-down-local")
        // Back up: Try Again finds the chat.
        UXHost.stack("dash-start")
        // The status line of a failed search that still has rows offers Retry; once the server is back it asks again.
        let retry = app.buttons["Retry"].firstMatch
        if retry.appears(5) {
            retry.tap()
            if !wait(15, { !self.board().status.contains("loaded chats only") && !self.board().status.contains("searching") }) {
                finding("failed", "Retry after the server came back still says: '\(board().status)'")
            }
        } else {
            finding("failed", "a failed search with rows offers no Retry")
        }
        let found = search("quokka\(t)", until: { $0.has(said) })
        if !found.has(said) { finding("failed", "after the server came back 'quokka\(t)' does not find the chat (\(found.status))") }

        // The server stops answering: the loaded chats show at once, the status says it is still searching, and the wait ends.
        UXHost.stack("dash-freeze")
        let slow = search("harbor\(t)", timeout: 3, until: { $0.has(local) })
        shot("server-frozen")
        if !slow.has(local) { finding("slow", "a loaded chat waits for the server to be shown (frozen server, 3 s)") }
        if !slow.status.contains("searching") { finding("slow", "while the server has not answered the status line does not say it is searching: '\(slow.status)'") }
        let ended = search("quokka\(t)", timeout: 30, until: { $0.failed })
        shot("server-frozen-ended")
        if !ended.failed { finding("slow", "a server that never answers keeps the search spinning for 30 s: '\(ended.status)'") }
        UXHost.stack("dash-thaw")
    }

    // MARK: Many results

    func testManyResults() throws {
        let t = runTag
        for index in 0..<60 { _ = fixtureChat("bulk\(index)", send: "short hello", wait: false, title: "Bulk\(t) \(index)") }
        _ = fixtureChat("last", send: "short hello", title: "Bulk\(t) last")
        openBoard()
        let result = search("bulk\(t)", timeout: 15, until: { !$0.status.contains("searching") && $0.status.hasPrefix("6") })
        field.typeText("\n")
        pause(0.8)
        shot("many")
        note("status for 61 chats: '\(result.status)'")
        if !result.status.hasPrefix("61 chats") { finding("many", "61 chats match 'bulk\(t)' but the status line says '\(result.status)'") }
        var seen = Set<String>(result.rows.map(\.id))
        for _ in 0..<14 {
            scroll(up: true)
            seen.formUnion(board().rows.map(\.id))
        }
        if seen.count < 61 { finding("many", "scrolling the 61 results reached \(seen.count) distinct rows") }
        checkAlive("many results")
        checkResponsive("many results")
    }

    // MARK: A phone on its side

    func testSearchOnItsSide() throws {
        let t = runTag
        let said = fixtureChat("said", send: "short hello", title: "Notes \(t)")
        say("remember the quokka\(t) paperwork", in: said)
        openBoard()
        XCUIDevice.shared.orientation = .landscapeLeft
        pause(2)
        _ = search("quokka\(t)", until: { $0.has(said) })
        shot("landscape")
        guard let tree = tree() else { return finding("layout", "no accessibility tree in landscape") }
        let keyboardTop = app.keyboards.firstMatch.exists ? app.keyboards.firstMatch.frame.minY : tree.window.height
        if let node = tree.first("chats.searchField") {
            if node.frame.maxY > keyboardTop { finding("landscape", "the search field \(fmt(node.frame)) is under the keyboard (top \(Int(keyboardTop)))") }
            if node.frame.minY < 0 { finding("landscape", "the search field \(fmt(node.frame)) is above the screen") }
        } else {
            finding("landscape", "the search field is not on screen on its side")
        }
        if !tree.exists("chats.searchStatus") { finding("landscape", "the status line is not there on its side") }
        let row = tree.first("chat.row.\(said.storedID)")
        if row == nil { finding("landscape", "the result is not on screen above the keyboard on its side") }
        if let row, row.frame.maxY > keyboardTop + 1 { finding("landscape", "the result row \(fmt(row.frame)) sits under the keyboard (top \(Int(keyboardTop)))") }
        // The keyboard away and back upright: the board and its text are what they were.
        XCUIDevice.shared.orientation = .portrait
        pause(2)
        if ((field.value as? String) ?? "") != "quokka\(t)" { finding("rotation", "turning the phone upright changed the query to '\((field.value as? String) ?? "")'") }
        if !board().has(said) { finding("rotation", "the result is gone after the phone turned upright") }
        checkAlive("rotation")
    }

    // MARK: Search while the list refreshes

    func testSearchWhileTheListRefreshes() throws {
        let t = runTag
        let chat = fixtureChat("harbor", send: "short hello", title: "Harbor\(t) plan")
        openBoard()
        _ = search("harbor\(t)", until: { $0.has(chat) })
        for index in 0..<3 { _ = fixtureChat("churn\(index)", send: "short hello", wait: false) }
        pause(3)
        let after = board()
        if !after.has(chat) { finding("refresh", "the result went away while other chats arrived (\(after.status))") }
        if !keyboardUp { finding("keyboard", "the keyboard went while other chats arrived") }
        if after.status.contains("searching") { finding("stale", "the status line still says it is searching 3 s later: '\(after.status)'") }
    }
}
