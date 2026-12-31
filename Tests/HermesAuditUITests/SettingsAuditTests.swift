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
            tap(title, "the new agent's title field", timeout: 3)
            title.typeText("Wren")
            pause(1.0)
            snap("agent-new-keyboard")
            // A downward drag inside the form dismisses the keyboard (a drag from the window edge would close the sheet).
            scroll(up: false, fast: false, in: element("newAgent.sheet"))
            pause(0.8)
            snap("agent-new-form")
            closeSheet()
        }
    }

    // MARK: Agent sub-pages (memory, skills, tools, details, memory provider, instructions)

    /// Every page under the default agent, in one launch: they differ in the row they open. Each page is a named step; one
    /// that fails is reported under its name and the next one still runs.
    func testAgentSubpages() throws {
        expect(
            "agent-memory", "agent-skills", "agent-tools", "agent-tools-end", "agent-details", "memory-provider",
            "agent-instructions", "agent-instructions-conflict"
        )
        let soul = auditHome + "/SOUL.md"
        guard let instructions = try? String(contentsOfFile: soul, encoding: .utf8) else {
            return XCTFail("no SOUL.md under the audit home at \(soul)")
        }
        defer { try? instructions.write(toFile: soul, atomically: true, encoding: .utf8) }
        openBots()
        continueAfterFailure = true
        inBothOrientations {
            page("agent-memory") {
                guard openRow("agent.memory", landmark: "memory.view") else { return }
                snap("agent-memory")
            }
            page("agent-skills") {
                guard openRow("agent.skills", landmark: "agent.skills.list") else { return }
                // Some switches off, so the board's off state is shot too (put back below).
                let off = ["skill.apple-notes", "skill.findmy"].map(element)
                for skill in off {
                    XCTAssertTrue(skill.waitForExistence(timeout: 5), "agent-skills: \(skill) is missing")
                    skill.tap()
                    pause(0.8)
                }
                snap("agent-skills")
                for skill in off where skill.exists { skill.tap(); pause(0.8) }
            }
            page("agent-tools") {
                guard openRow("agent.tools", landmark: "agent.tools.list") else { return }
                snap("agent-tools")
                scrollToEnd()
                snap("agent-tools-end")
            }
            page("agent-details") {
                reveal("agent.options")
                tap(element("agent.options"), "agent-details: the options menu")
                tap(app.buttons["Edit Details"], "agent-details: Edit Details")
                XCTAssertTrue(element("agent.title").waitForExistence(timeout: 10), "agent-details: the details sheet did not open")
                pause(1.0)
                snap("agent-details")
                closeSheet()
            }
            page("memory-provider") {
                guard openRow("agent.memory", landmark: "memory.view"),
                      openRow("memory.provider", landmark: "memory.providers")
                else { return }
                snap("memory-provider")
            }
            // Edited, then a conflict: SOUL.md is rewritten on the server's disk while the editor is open.
            page("agent-instructions") {
                guard openRow("agent.instructions", landmark: "instructions.editor") else { return }
                let editor = element("instructions.editor")
                editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                pause(1.0)
                editor.typeText(" Be brief.")
                scroll(up: false, fast: false, in: editor)
                dragKeyboardAway()
                snap("agent-instructions")
                try? (instructions + "\nChanged elsewhere.\n").write(toFile: soul, atomically: true, encoding: .utf8)
                tap(element("instructions.save"), "agent-instructions: Save")
                pause(1.5)
                snap("agent-instructions-conflict")
                try? instructions.write(toFile: soul, atomically: true, encoding: .utf8)
                tap(app.buttons["Use Theirs"], "agent-instructions: Use Theirs")
                pause(0.8)
                tap(element("instructions.cancel"), "agent-instructions: Cancel")
                if app.buttons["Discard Changes"].waitForExistence(timeout: 2) { app.buttons["Discard Changes"].tap() }
            }
        }
    }

    /// One agent sub-page as a named step, from the agent page; afterwards the Bots root again, whatever state it was left in.
    private func page(_ name: String, _ body: () -> Void) {
        XCTContext.runActivity(named: name) { _ in
            let failures = testRun?.failureCount ?? 0
            if !element("agent.page").exists { openAgentPageFromBots() }
            body()
            popToRoot("bots.list")
            // A failed step can leave a sheet or an alert behind, which would fail every page after it.
            if (testRun?.failureCount ?? 0) > failures {
                launch()
                openTab("bots")
            }
        }
    }

    /// Opens the row `identifier` and waits for `landmark`; false (and a failure that names the row) when either is missing.
    private func openRow(_ identifier: String, landmark: String) -> Bool {
        reveal(identifier)
        guard element(identifier).waitForExistence(timeout: 5) else {
            XCTFail("\(identifier) is missing")
            return false
        }
        element(identifier).tap()
        guard element(landmark).waitForExistence(timeout: 10) else {
            XCTFail("\(identifier): \(landmark) did not open")
            return false
        }
        pause(1.5)
        return true
    }

    private var auditHome: String { ProcessInfo.processInfo.environment["HERMES_AUDIT_HOME"] ?? "" }

    /// Opens the first memory entry, changes it on the server's disk while the editor is open, and saves: the conflict sheet.
    func testMemoryConflict() throws {
        expect("memory-editor", "memory-conflict")
        let home = auditHome + "/memories/MEMORY.md"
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

    /// The provider list with one provider in use (honcho: a fake ready provider seeded in the audit home) and with the
    /// configured provider missing from the host ("Not installed"): the audit home's config.yaml is rewritten for each.
    func testMemoryProviderStates() throws {
        expect("memory-provider-in-use", "memory-provider-missing", "memory-provider-page-in-use")
        let path = auditHome + "/config.yaml"
        guard let original = try? String(contentsOfFile: path, encoding: .utf8) else { return XCTFail("no config at \(path)") }
        defer { try? original.write(toFile: path, atomically: true, encoding: .utf8) }
        openBots()
        inBothOrientations {
            for (tag, name) in [("in-use", "honcho"), ("missing", "zep")] {
                try? (original + "memory:\n  provider: \(name)\n").write(toFile: path, atomically: true, encoding: .utf8)
                openAgentPageFromBots()
                reveal("agent.memory")
                tap(element("agent.memory"), "the memory row")
                XCTAssertTrue(element("memory.view").waitForExistence(timeout: 10), "memory did not open")
                pause(1.5)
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
}
