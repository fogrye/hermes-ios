// swiftlint:disable line_length - the lab's scenarios carry one-sentence findings with interpolated frames
import XCTest

struct UXFinding: Codable {
    var invariant: String
    var detail: String
    var shot: String?
}

struct UXResult: Codable {
    var scenario: String
    var suite: String
    var tag: String
    var status: String
    var findings: [UXFinding]
    var errors: [String]
    var notes: [String]
    var crashes: [String]
    var startedAt: String
    var seconds: Double
    var title: String
}

/// A chat the lab made on the server through the second client.
struct UXChat {
    var storedID: String
    var title: String
}

/// Base of every UX-lab scenario. Lifecycle: the host starts the video and the log window, the scenario drives the app and asks
/// the invariants (`UXInvariants.swift`) whenever the state should be settled, and tearDown takes the closing evidence, checks
/// the basics once more, restores the server and the simulator, and writes `result.json`. A broken invariant is a *finding*
/// (the app's fault; the scenario goes on); a harness failure (`XCTFail`: a control that never shows) makes the scenario an
/// ERROR, never a verdict on the app.
@MainActor
class UXCase: AuditCase {
    var suite = ""
    var scenario = ""
    var dir = ""
    var findings: [UXFinding] = []
    var notes: [String] = []
    var video = true
    /// Set by scenarios that change the simulator (appearance, text size, reduce motion): put back by tearDown.
    var simDirty = false
    let runTag = String(UUID().uuidString.prefix(4)).lowercased()
    private var started = Date()
    private var shotCount = 0
    private var skippedHere = false
    /// The named step of a merged scenario that is running: its findings and pictures carry the name.
    private var currentStep: String?
    /// Why the runner, not the app, spoiled this attempt: an ERROR (and so a retry) unless the app broke an invariant.
    private var harnessErrors: [String] = []
    /// Stand-ins for what `checkResponsive` times (the app, then springboard and the host), for proving its verdicts.
    var answerProbe: (() -> TimeInterval)?
    var controlProbe: (() -> [TimeInterval])?

    // MARK: Lifecycle

    override func setUp() async throws {
        try await super.setUp()
        try XCTSkipUnless(UXHost.isAvailable, "Run through scripts/ux-lab.sh (UX_CTL is not set).")
        let parts = name.dropFirst(2).dropLast().split(separator: " ")
        suite = String(parts.first ?? "Suite")
        scenario = String(parts.last ?? "scenario").replacingOccurrences(of: "test", with: "", options: .anchored)
        scenario = scenario.prefix(1).lowercased() + scenario.dropFirst()
        dir = "\(UXHost.out)/\(UXHost.tag)/\(suite)/\(scenario)"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        for stale in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where stale != "video.mp4" {
            try? FileManager.default.removeItem(atPath: "\(dir)/\(stale)")
        }
        started = Date()
        ensureServer()
        UXHost.call("mark-start", extra: ["dir": dir, "video": video])
    }

    override func tearDown() async throws {
        let failed = (testRun?.failureCount ?? 0) > 0
        if app.state == .runningForeground || app.state == .runningBackground {
            if app.state == .runningForeground {
                shot("after")
                if !failed { checkAlive("end of scenario") }
                // The dump is for whoever has to find out why a scenario did not pass; a passing one does not pay for it.
                if failed || !findings.isEmpty || !harnessErrors.isEmpty {
                    try? app.debugDescription.write(toFile: "\(dir)/tree.txt", atomically: true, encoding: .utf8)
                }
            }
        } else if !failed, app.state != .notRunning || launchedOnce {
            finding("alive", "the app is not running at the end of the scenario (state \(app.state.rawValue))")
        }
        restoreEnvironment()
        var crashes: [String] = []
        let end = UXHost.call("mark-end", extra: ["dir": dir])
        if let data = end.out.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            crashes = object["crashes"] as? [String] ?? []
            for crash in crashes { finding("crash", "a crash report appeared during the scenario: \(crash)") }
        }
        // A finding stands: failing the test over the runner as well would turn a FAIL into an ERROR, which a retry can clear.
        if !harnessErrors.isEmpty, findings.isEmpty {
            continueAfterFailure = true
            XCTFail(harnessErrors.joined(separator: "; "))
        }
        let skipped = testRun?.hasBeenSkipped ?? false
        let failures = testRun?.failureCount ?? 0
        let errors = (failures > 0 ? ["\(failures) XCTest failure(s): see the xcresult and tree.txt"] : []) + harnessErrors
        let status = skipped ? "SKIP" : failures > 0 ? "ERROR" : findings.isEmpty ? "PASS" : "FAIL"
        let result = UXResult(
            scenario: scenario, suite: suite, tag: UXHost.tag, status: status, findings: findings, errors: errors, notes: notes,
            crashes: crashes, startedAt: ISO8601DateFormatter().string(from: started), seconds: Date().timeIntervalSince(started),
            title: scenario
        )
        if let data = try? JSONEncoder().encode(result) { FileManager.default.createFile(atPath: "\(dir)/result.json", contents: data) }
        try await super.tearDown()
    }

    /// Every scenario starts with the dashboard and the mock provider up (a fault scenario before it may have stopped them, or
    /// revoked the phone's session: `restore-secret` brings the dashboard back accepting it).
    func ensureServer() {
        let status = UXHost.stack("status")
        if status.out.contains("session rotated") {
            UXHost.stack("restore-secret")
        } else if !status.out.contains("dashboard up") {
            UXHost.stack("dash-start")
        }
        if !status.out.contains("mock up") { UXHost.stack("mock-start") }
    }

    private func restoreEnvironment() {
        Self.standUpright()
        if simDirty {
            UXHost.sim("ui", "$UDID", "content_size", "large")
            UXHost.sim("ui", "$UDID", "appearance", "light")
            simDirty = false
        }
        ensureServer()
    }

    private var launchedOnce = false

    // MARK: Steps

    /// One case of a merged scenario: the launch and sign-in are shared, the chat and everything checked are its own. A broken
    /// invariant is a finding named after the step, and a control that never shows ends only this step's usefulness: the
    /// scenario goes on (as an ERROR) with the next one, which starts from the chat list.
    func step(_ name: String, _ body: () throws -> Void) rethrows {
        continueAfterFailure = true
        currentStep = name
        shotCount = 0
        note("step \(name)")
        defer { currentStep = nil }
        try body()
        // What the end of a scenario of its own would have done.
        if app.state == .runningForeground {
            shot("after")
            checkAlive("end of the step")
        } else {
            finding("alive", "the app is not running at the end of the step (state \(app.state.rawValue))")
        }
        restoreEnvironment()
    }

    /// Launches and signs in once per scenario (again when an earlier step left the app gone); afterwards a step leaves
    /// whatever screen the one before it was on for the chat list.
    func startIfNeeded() {
        guard launchedOnce, app.state == .runningForeground else {
            start()
            return
        }
        // What a step that failed half way may have left open: a sheet, the search board.
        if app.buttons["Done"].firstMatch.exists { closeSheet() }
        if app.buttons["chats.searchClose"].exists { closeSearch() }
        // Back buttons only: `popToRoot` takes the first bar button of another tab's root for one.
        for _ in 0..<4 {
            let back = app.buttons["BackButton"].firstMatch
            guard back.exists else { break }
            guard back.isHittable else {
                // Something the step before left open covers the screen. That step has been judged; this one starts clean.
                note("the step before left the Back button covered: the app is started again")
                start()
                return
            }
            dragKeyboardAway()
            back.tap()
            pause(0.9)
        }
        if !element("chats.list").exists { openTab("chats") }
    }

    // MARK: Launch

    /// Launches the app signed in with a clean slate (or from its caches with `reset: false`).
    @discardableResult
    func start(reset: Bool = true) -> XCUIApplication {
        launchedOnce = true
        return launch(signedIn: true, reset: reset)
    }

    // MARK: Evidence

    func note(_ text: String) {
        notes.append(text)
        XCTContext.runActivity(named: text) { _ in }
    }

    func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let file = currentStep.map { "\($0)-\(name)" } ?? name
        try? png.write(to: URL(fileURLWithPath: "\(dir)/\(file).png"))
    }

    func before() { shot("before") }

    /// Records that the runner spoiled this attempt; the scenario goes on.
    func harnessError(_ detail: String) {
        harnessErrors.append(currentStep.map { "[\($0)] \(detail)" } ?? detail)
    }

    /// Records a broken invariant (the app's fault) with a screenshot; the scenario goes on.
    func finding(_ invariant: String, _ detail: String) {
        let detail = currentStep.map { "[\($0)] \(detail)" } ?? detail
        if findings.contains(where: { $0.invariant == invariant && $0.detail == detail }) { return }
        shotCount += 1
        var name: String?
        if shotCount <= 4 {
            // `shot` puts the step's name in front; the report looks for `finding-*` and the result names the file.
            name = currentStep.map { "\($0)-finding-\(shotCount)" } ?? "finding-\(shotCount)"
            let png = XCUIScreen.main.screenshot().pngRepresentation
            try? png.write(to: URL(fileURLWithPath: "\(dir)/\(name!).png"))
        }
        findings.append(UXFinding(invariant: invariant, detail: detail, shot: name))
        XCTContext.runActivity(named: "FINDING \(invariant): \(detail)") { _ in }
    }

    // MARK: Server-side fixtures

    /// A chat on the server made by the second client: `title` (unique per run), optionally with a first message that has
    /// finished before this returns.
    func fixtureChat(_ label: String, send: String? = "short hello", wait: Bool = true, profile: String? = nil, title custom: String? = nil) -> UXChat {
        let title = custom ?? "UX \(label) \(runTag)"
        var args = ["create", "--title", title]
        if let send { args += ["--send", send] }
        let reply = UXHost.call("client", args: (profile.map { ["--profile", $0] } ?? []) + args, timeout: 60)
        guard let id = jsonString(reply.out, "stored_id") else {
            XCTFail("fixture chat failed: \(reply.out)")
            return UXChat(storedID: "", title: title)
        }
        let chat = UXChat(storedID: id, title: title)
        if wait, send != nil { waitServerIdle(chat) }
        return chat
    }

    /// Waits until the server has no running turn in `chat` (`session.active_list`, asked through the second device); whether it did.
    @discardableResult
    func waitServerIdle(_ chat: UXChat, timeout: TimeInterval = 90) -> Bool {
        let reply = UXHost.call("client", args: ["wait-idle", chat.storedID, "--timeout", String(Int(timeout))], timeout: timeout + 20)
        return reply.ok && reply.out.contains("\"idle\": true")
    }

    /// Waits until the stored history of `chat` ends in a reply (the last row is the assistant's), polling the server every few
    /// seconds; whether it did. After a restart the server writes a crash-recovery note and starts the turn again from a cold
    /// agent, so for a while nothing runs and `waitServerIdle` (and the app) say idle before that next turn begins; only a
    /// stored reply says the work is over.
    @discardableResult
    func waitServerReply(_ chat: UXChat, timeout: TimeInterval = UXCase.serverTurnBudget) -> Bool {
        wait(timeout) {
            let answered = self.serverHistory(chat).last?.role == "assistant"
            if !answered { self.pause(3) }
            return answered
        }
    }

    func jsonString(_ text: String, _ key: String) -> String? {
        guard let start = text.firstIndex(of: "{"), let data = String(text[start...]).data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object[key] as? String
    }

    /// The server's stored rows of a chat: `[(id, role, text, toolCalls)]`.
    func serverHistory(_ chat: UXChat) -> [(id: Int, role: String, text: String, tools: Int)] {
        let reply = UXHost.call("client", args: ["history", chat.storedID], timeout: 40)
        guard let start = reply.out.firstIndex(of: "["), let data = String(reply.out[start...]).data(using: .utf8),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return rows.map { ($0["id"] as? Int ?? 0, $0["role"] as? String ?? "", $0["text"] as? String ?? "", $0["tool_calls"] as? Int ?? 0) }
    }
}

// MARK: System alerts

extension UXCase {
    var springboard: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.springboard") }

    /// The title of a system alert that is up (a permission prompt, say), or nil.
    func systemAlert() -> String? {
        let alert = springboard.alerts.firstMatch
        return alert.exists ? alert.label : nil
    }

    func dismissSystemAlert() {
        let alert = springboard.alerts.firstMatch
        for label in ["Don’t Allow", "Don't Allow", "Not Now", "Cancel", "OK", "Allow"] where alert.buttons[label].firstMatch.exists {
            alert.buttons[label].firstMatch.tap()
            pause(0.8)
            return
        }
    }
}

extension UXCase {
    /// Opens a `hermes://` link the way another app would (`simctl openurl`) and answers the system's "Open in Hermes?" sheet.
    func openLink(_ url: String) {
        UXHost.sim("openurl", "$UDID", url)
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if alert.appears(6) {
            let open = alert.buttons["Open"].firstMatch
            if open.exists { open.tap() }
            pause(1.5)
        }
    }
}
// swiftlint:enable line_length
