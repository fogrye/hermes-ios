import XCTest

/// Settings and every screen under it, the agent page, the new agent sheet.
@MainActor
final class SettingsAuditTests: AuditCase {
    private func openSettings() {
        launch()
        openTab("settings")
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 20), "Settings did not appear")
        pause(1.5)
    }

    /// The Bots tab, from which the agent page opens through a row's "Agent Settings" (the Settings list holds them behind a row).
    private func openBots() {
        launch()
        openTab("bots")
        XCTAssertTrue(element("bots.list").waitForExistence(timeout: 20), "the bots list did not appear")
        pause(1.5)
    }

    private func openAgentPageFromBots() {
        popToRoot("bots.list")
        scrollToTop(rowPrefix: "bot.row.")
        let row = element("bot.row.default")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the default agent row is missing")
        row.press(forDuration: 1.2)
        tap(app.buttons["Agent Settings"], "Agent Settings")
        XCTAssertTrue(element("agent.page").waitForExistence(timeout: 10), "the agent page did not open")
        pause(1.5)
    }

    func testSettings() throws {
        expect("settings", "settings-2", "settings-3", "settings-bottom")
        openSettings()
        inBothOrientations {
            scrollToTop()
            snap("settings")
            scroll(up: true, fast: false)
            snap("settings-2")
            scroll(up: true, fast: false)
            snap("settings-3")
            scrollToEnd()
            snap("settings-bottom")
            checkClearsTabBar(rowPrefix: "settings.signOut", "Settings end")
            scrollToTop()
        }
    }

    /// The New Agent sheet alone (its Cancel / Create capsules).
    func testNewAgentSheet() throws {
        expect("new-agent-sheet")
        openBots()
        inBothOrientations {
            tap(element("bots.new"), "the new agent button")
            XCTAssertTrue(element("newAgent.sheet").waitForExistence(timeout: 10), "the new agent sheet did not open")
            pause(1.0)
            snap("new-agent-sheet")
            closeSheet()
        }
    }

    func testAgentPage() throws {
        expect("agent-page", "agent-page-2", "agent-new-sheet", "agent-new-keyboard", "agent-new-form")
        openBots()
        inBothOrientations {
            openAgentPageFromBots()
            pause(1.5)
            snap("agent-page")
            scroll(up: true, fast: false)
            pause(0.8)
            snap("agent-page-2")
            popToRoot("bots.list")

            tap(element("bots.new"), "the new agent button")
            XCTAssertTrue(element("newAgent.sheet").waitForExistence(timeout: 10), "the new agent sheet did not open")
            snap("agent-new-sheet")
            let title = element("newAgent.title")
            if tapIfPresent(title, timeout: 3) {
                title.typeText("Wren")
                pause(1.0)
                snap("agent-new-keyboard")
            } else {
                snap("agent-new-keyboard")
            }
            // A downward drag inside the form dismisses the keyboard (a drag from the window edge would close the sheet).
            scroll(up: false, fast: false, in: element("newAgent.sheet"))
            pause(0.8)
            snap("agent-new-form")
            closeSheet()
        }
    }

    func testAgentMemory() throws {
        expect("agent-memory")
        openBots()
        inBothOrientations {
            openAgentPageFromBots()
            reveal("agent.memory")
            tap(element("agent.memory"), "the memory row")
            XCTAssertTrue(element("memory.view").waitForExistence(timeout: 10), "memory did not open")
            pause(1.5)
            snap("agent-memory")
            popToRoot("bots.list")
        }
    }

    /// Opens the first memory entry, changes it on the server's disk while the editor is open, and saves: the conflict sheet.
    func testMemoryConflict() throws {
        expect("memory-editor", "memory-conflict")
        let home = (ProcessInfo.processInfo.environment["HERMES_AUDIT_HOME"] ?? "") + "/memories/MEMORY.md"
        guard let original = try? String(contentsOfFile: home, encoding: .utf8) else {
            return XCTFail("no MEMORY.md under the audit home at \(home)")
        }
        defer { try? original.write(toFile: home, atomically: true, encoding: .utf8) }
        openBots()
        inBothOrientations {
            openAgentPageFromBots()
            reveal("agent.memory")
            tap(element("agent.memory"), "the memory row")
            XCTAssertTrue(element("memory.view").waitForExistence(timeout: 10), "memory did not open")
            pause(1.0)
            tap(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'iOS app lives'")).firstMatch, "the first note")
            XCTAssertTrue(element("memory.editor").waitForExistence(timeout: 10), "the editor did not open")
            snap("memory-editor")
            element("memory.editor").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).tap()
            pause(1.5)
            if !app.keyboards.firstMatch.exists {
                element("memory.editor").coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).tap()
                pause(1.5)
            }
            element("memory.editor").typeText(" Also on Mondays.")
            let changed = original.replacingOccurrences(of: "Run scripts/test.sh before", with: "Run the unit tests before")
            try? changed.write(toFile: home, atomically: true, encoding: .utf8)
            tap(element("memory.editor.save"), "Save")
            pause(2.0)
            snap("memory-conflict")
            try? original.write(toFile: home, atomically: true, encoding: .utf8)
            tap(element("memory.editor.useTheirs"), "Use Theirs")
            pause(0.8)
            tap(element("memory.editor.cancel"), "Cancel")
            if app.buttons["Discard Changes"].waitForExistence(timeout: 2) { app.buttons["Discard Changes"].tap() }
            popToRoot("bots.list")
        }
    }

    // MARK: Agent sub-pages (skills, tools, instructions, details, memory provider)

    private func openAgentRow(_ identifier: String, landmark: String) {
        openAgentPageFromBots()
        reveal(identifier)
        tap(element(identifier), identifier)
        XCTAssertTrue(element(landmark).waitForExistence(timeout: 10), "\(landmark) did not open")
        pause(1.5)
    }

    func testAgentSkills() throws {
        expect("agent-skills")
        openBots()
        inBothOrientations {
            openAgentRow("agent.skills", landmark: "agent.skills.list")
            // Some switches off, so the board's off state is shot too (put back below).
            let off = ["skill.apple-notes", "skill.findmy"]
            for id in off where element(id).waitForExistence(timeout: 5) { element(id).tap(); pause(0.8) }
            snap("agent-skills")
            for id in off where element(id).exists { element(id).tap(); pause(0.8) }
            popToRoot("bots.list")
        }
    }

    func testAgentTools() throws {
        expect("agent-tools", "agent-tools-end")
        openBots()
        inBothOrientations {
            openAgentRow("agent.tools", landmark: "agent.tools.list")
            snap("agent-tools")
            scrollToEnd()
            snap("agent-tools-end")
            popToRoot("bots.list")
        }
    }

    /// The instructions editor, edited, then a conflict: SOUL.md is rewritten on the server's disk while the editor is open.
    func testAgentInstructions() throws {
        expect("agent-instructions", "agent-instructions-conflict")
        let home = (Self.screens as NSString).deletingLastPathComponent + "/audit/home"
        var path = home + "/SOUL.md"
        if !FileManager.default.fileExists(atPath: path) {
            let found = FileManager.default.enumerator(atPath: home)?.compactMap { $0 as? String }
                .first { $0.hasSuffix("SOUL.md") && !$0.contains("/skills/") }
            path = found.map { home + "/" + $0 } ?? path
        }
        let original = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        defer { try? original.write(toFile: path, atomically: true, encoding: .utf8) }
        openBots()
        inBothOrientations {
            openAgentRow("agent.instructions", landmark: "instructions.editor")
            let editor = element("instructions.editor")
            editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            pause(1.0)
            editor.typeText(" Be brief.")
            scroll(up: false, fast: false, in: editor)
            dragKeyboardAway()
            snap("agent-instructions")
            try? (original + "\nChanged elsewhere.\n").write(toFile: path, atomically: true, encoding: .utf8)
            tap(element("instructions.save"), "Save")
            pause(1.5)
            snap("agent-instructions-conflict")
            try? original.write(toFile: path, atomically: true, encoding: .utf8)
            tap(app.buttons["Use Theirs"], "Use Theirs")
            pause(0.8)
            tap(element("instructions.cancel"), "Cancel")
            if app.buttons["Discard Changes"].waitForExistence(timeout: 2) { app.buttons["Discard Changes"].tap() }
            popToRoot("bots.list")
        }
    }

    func testAgentDetails() throws {
        expect("agent-details")
        openBots()
        inBothOrientations {
            openAgentPageFromBots()
            tap(element("agent.options"), "the options menu")
            tap(app.buttons["Edit Details"], "Edit Details")
            XCTAssertTrue(element("agent.title").waitForExistence(timeout: 10), "the details sheet did not open")
            pause(1.0)
            snap("agent-details")
            closeSheet()
            popToRoot("bots.list")
        }
    }

    func testMemoryProvider() throws {
        expect("memory-provider")
        openBots()
        inBothOrientations {
            openAgentRow("agent.memory", landmark: "memory.view")
            reveal("memory.provider")
            tap(element("memory.provider"), "the provider row")
            XCTAssertTrue(element("memory.providers").waitForExistence(timeout: 10), "the providers screen did not open")
            pause(1.5)
            snap("memory-provider")
            popToRoot("bots.list")
        }
    }

    /// The provider list with one provider in use (honcho: a fake ready provider seeded in the audit home) and with the
    /// configured provider missing from the host ("Not installed"): the audit home's config.yaml is rewritten for each.
    func testMemoryProviderStates() throws {
        expect("memory-provider-in-use", "memory-provider-missing", "memory-provider-page-in-use")
        let path = (Self.screens as NSString).deletingLastPathComponent + "/audit/home/config.yaml"
        guard let original = try? String(contentsOfFile: path, encoding: .utf8) else { return XCTFail("no config at \(path)") }
        defer { try? original.write(toFile: path, atomically: true, encoding: .utf8) }
        openBots()
        inBothOrientations {
            for (tag, name) in [("in-use", "honcho"), ("missing", "zep")] {
                try? (original + "memory:\n  provider: \(name)\n").write(toFile: path, atomically: true, encoding: .utf8)
                openAgentRow("agent.memory", landmark: "memory.view")
                reveal("memory.provider")
                tap(element("memory.provider"), "the provider row")
                XCTAssertTrue(element("memory.providers").waitForExistence(timeout: 10), "the providers screen did not open")
                pause(2.0)
                snap("memory-provider-\(tag)")
                if tag == "in-use" {
                    tap(element("memory.provider.honcho"), "the honcho row")
                    XCTAssertTrue(element("memory.provider.page").waitForExistence(timeout: 10), "the provider page did not open")
                    pause(1.5)
                    snap("memory-provider-page-in-use")
                }
                popToRoot("bots.list")
            }
        }
    }

    func testSettingsSubscreens() throws {
        expect("settings-working-indicator", "settings-edit-models", "settings-files", "settings-busy-send-menu", "settings-links-menu")
        openSettings()
        inBothOrientations {
            scrollToTop()
            reveal("settings.workingIndicator")
            tap(element("settings.workingIndicator"), "the working indicator row")
            pause(1.5)
            snap("settings-working-indicator")
            popToNavigationRoot("Settings")

            reveal("settings.editModels")
            tap(element("settings.editModels"), "the edit models row")
            pause(2.0)
            snap("settings-edit-models")
            popToNavigationRoot("Settings")

            reveal("settings.files")
            tap(element("settings.files"), "the files row")
            XCTAssertTrue(element("files.sheet").waitForExistence(timeout: 10), "the files sheet did not open")
            pause(2.0)
            snap("settings-files")
            closeSheet()

            reveal("settings.busySend")
            tap(element("settings.busySend"), "the send while working picker")
            snap("settings-busy-send-menu")
            tapAway()

            reveal("settings.linksOpenIn")
            tap(element("settings.linksOpenIn"), "the links picker")
            snap("settings-links-menu")
            tapAway()
        }
    }

    /// Settings → Agents.
    func testSettingsAgentsList() throws {
        expect("settings-agents")
        openSettings()
        inBothOrientations {
            scrollToTop()
            tap(element("settings.agents"), "the agents row")
            XCTAssertTrue(element("agents.new").waitForExistence(timeout: 10), "the agents list did not open")
            pause(1.2)
            snap("settings-agents")
            popToNavigationRoot("Settings")
        }
    }

    /// ⌘/ (the hardware keyboard shortcut) opens the shortcut sheet.
    func testShortcutsSheet() throws {
        expect("shortcuts")
        openSettings()
        app.typeKey("/", modifierFlags: .command)
        XCTAssertTrue(element("shortcuts.list").waitForExistence(timeout: 10), "the shortcut sheet did not open")
        inBothOrientations {
            pause(1.0)
            snap("shortcuts")
        }
    }

    /// Scrolls the Settings form until `identifier` is on screen.
    private func reveal(_ identifier: String) {
        scrollToTop()
        for _ in 0..<30 where !(element(identifier).exists && element(identifier).isHittable) { scroll(up: true, fast: false) }
        pause(0.5)
    }
}
