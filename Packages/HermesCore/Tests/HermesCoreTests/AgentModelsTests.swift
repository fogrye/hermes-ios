import Foundation
import Testing
@testable import HermesCore

@Suite("Agent models")
struct AgentModelsTests {
    @Test func profileDescribeDecodes() throws {
        let description = try Fixture.decode(ProfileDescription.self, from: "profile-describe")
        #expect(description.name == "scout")
        #expect(description.description == "Research helper")
        #expect(description.soul == "# Scout\nYou research.")
        #expect(description.modelProvider == "anthropic")
        #expect(description.model == "claude-sonnet-5")
        #expect(description.skills.count == 3)
        #expect(description.disabledSkills.count == 1)
        #expect(description.toolsets.map(\.name) == ["web", "browser", "terminal", "file"])
        #expect(description.toolsets[0].label == "🔍 Web Search & Scraping")
        #expect(description.toolsets[0].toolCount == 2)
        #expect(description.toolsets.filter(\.enabled).count == 3)
        #expect(!description.toolsetsPinned)
        #expect(description.mcpServers == [
            ProfileMCPServer(name: "github", enabled: true, transport: "http"),
            ProfileMCPServer(name: "local-files", enabled: false, transport: "stdio"),
        ])
    }

    @Test func describeToleratesMissingAndMistypedFields() throws {
        let json = #"{"name":"bare","model":null,"skills":"nope","toolsets":[{"name":"web","enabled":1}],"toolsets_pinned":true}"#
        let description = try JSONDecoder().decode(ProfileDescription.self, from: Data(json.utf8))
        #expect(description.soul.isEmpty && description.model.isEmpty && description.modelProvider.isEmpty)
        #expect(description.skills.isEmpty)
        #expect(description.toolsets == [ProfileToolset(name: "web", label: "web", enabled: true)])
        #expect(description.toolsetsPinned)
    }

    @Test func skillsListDecodes() throws {
        let skills = try Fixture.decode([SkillInfo].self, from: "skills-list")
        #expect(skills.count == 4)
        #expect(skills[0].name == "apple-notes")
        #expect(skills[0].category == "apple")
        #expect(skills[0].description.hasPrefix("Manage Apple Notes"))
        #expect(skills.map(\.enabled) == [true, false, true, true])
    }

    @Test func rosterRowsCarryTheRawLookAndItsRevision() throws {
        struct Envelope: Decodable { var profiles: [BotProfile] }
        let rows = try Fixture.decode(Envelope.self, from: "profiles-list-meta").profiles
        let defaultRow = try #require(rows.first { $0.name == "default" })
        // The server reports revisions for every row (`{}` = nothing written yet = revision 0).
        #expect(defaultRow.metaRevision == 0)
        #expect(defaultRow.rawMeta == nil)

        let scout = try #require(rows.first { $0.name == "scout" })
        #expect(scout.metaRevision == 1)
        #expect(scout.meta?.title == "Scout")
        #expect(scout.meta?.color == "#3b82f6")
        #expect(scout.rawMeta?["shape"] == .string("circle"), "keys the app does not model survive for merging")
    }

    @Test func serversWithoutRevisionsReportNone() throws {
        let row = try JSONDecoder().decode(BotProfile.self, from: Data(#"{"name":"old","ui_meta":{"hermes-bots":{"title":"Old"}}}"#.utf8))
        #expect(row.metaRevision == nil)
        #expect(row.meta?.title == "Old")
    }

    // MARK: profiles.configure results

    @Test func configureSuccessReadsEverySection() throws {
        let result = ProfileConfigureResult(result: try #require(JSONValue.parse(
            #"{"ok":true,"applied":{"ui_meta":true,"ui_meta_revisions":{"hermes-bots":4},"soul":true,"description":true}}"#
        )))
        #expect(result.ok)
        #expect(result.applied.uiMeta == true)
        #expect(result.applied.soul == true)
        #expect(result.applied.description == true)
        #expect(result.applied.model == nil, "sections that were not asked for are nil")
        #expect(result.applied.uiMetaRevisions == ["hermes-bots": 4])
        #expect(result.applied.allLanded)
        #expect(result.confirmMessage == nil)
    }

    @Test func aRevisionConflictIsReportedWithTheActualRevision() throws {
        // As captured from a dashboard: the write is rejected and the error swallowed into `applied.ui_meta`.
        let result = ProfileConfigureResult(result: try #require(JSONValue.parse(
            ##"{"ok":false,"applied":{"ui_meta":false,"ui_meta_conflicts":{"hermes-bots":{"expected":0,"actual":1}},"##
                + ##""ui_meta_revisions":{"hermes-bots":1}}}"##
        )))
        #expect(!result.ok)
        #expect(result.applied.uiMeta == false)
        #expect(result.applied.uiMetaConflicts == ["hermes-bots": 1])
        #expect(!result.applied.allLanded)
    }

    @Test func aGuardedModelAsksForConfirmationAndWritesNothing() throws {
        let result = ProfileConfigureResult(result: try #require(JSONValue.parse(
            #"{"ok":true,"applied":{},"confirm_required":true,"confirm_message":"Billed per token."}"#
        )))
        #expect(result.confirmMessage == "Billed per token.")
        #expect(result.applied.model == nil)
    }

    @Test func sectionsFailIndependently() throws {
        let result = ProfileConfigureResult(result: try #require(JSONValue.parse(
            #"{"ok":false,"applied":{"model":true,"skills":false,"toolsets":true}}"#
        )))
        #expect(result.applied.model == true && result.applied.skills == false)
        #expect(!result.applied.allLanded)
    }

    // MARK: Handles

    @Test(arguments: [
        ("research-bot", nil), ("a", nil), ("bot_2", nil), ("0day", nil),
        ("", AgentHandle.Problem.empty), ("Research", .invalidCharacters), ("-bot", .invalidCharacters),
        ("my bot", .invalidCharacters), ("bot!", .invalidCharacters), ("émile", .invalidCharacters),
        ("hermes", .reserved), ("default", .reserved), ("test", .reserved), ("tmp", .reserved), ("root", .reserved), ("sudo", .reserved),
        (String(repeating: "a", count: 65), .tooLong),
    ])
    func handleRules(handle: String, expected: AgentHandle.Problem?) {
        #expect(AgentHandle.problem(with: handle) == expected)
    }

    @Test func aTakenHandleIsReported() {
        #expect(AgentHandle.problem(with: "scout", existing: ["default", "scout"]) == .taken)
        #expect(AgentHandle.problem(with: "scout2", existing: ["default", "scout"]) == nil)
    }

    @Test func typedNamesBecomeHandles() {
        #expect(AgentHandle.normalized("  Research Bot ") == "research-bot")
        #expect(AgentHandle.normalized("ABC") == "abc")
    }

    @Test func duplicatesTakeTheFirstFreeSuffixAndKeepWithinTheLengthLimit() {
        #expect(AgentHandle.duplicateName(of: "scout", existing: ["scout"]) == "scout-2")
        #expect(AgentHandle.duplicateName(of: "scout", existing: ["scout", "scout-2", "scout-3"]) == "scout-4")
        let long = String(repeating: "x", count: 64)
        let name = AgentHandle.duplicateName(of: long, existing: [long])
        #expect(name?.count == 64 && name?.hasSuffix("-2") == true, "the base is cut, never the suffix")
        #expect(AgentHandle.duplicateName(of: "a", existing: (2..<100).map { "a-\($0)" }) == nil)
    }

    // MARK: Look merge

    @Test func theLookIsMergedKeyWiseAndLocalKeysNeverTravel() {
        let existing: JSONValue = .object([
            "title": .string("Scout"), "shape": .string("hexagon"), "image": .string("data:image/png;base64,AAAA"),
            "chat": .string("local-session"), "pet": .object([:]), "pinned": .bool(true),
        ])
        let merged = BotMetaDocument.merged(existing: existing, changes: [
            "color": .string("#E5484D"), "title": .null, "hidden": .bool(false), "image": .string("data:other"),
        ])
        #expect(merged == .object([
            "shape": .string("hexagon"), "pinned": .bool(true), "color": .string("#E5484D"), "hidden": .bool(false),
        ]))
    }

    @Test func aLookCanBeBuiltFromNothing() {
        #expect(BotMetaDocument.merged(existing: nil, changes: ["title": .string("A")]) == .object(["title": .string("A")]))
    }
}

@Suite("Session keys")
struct SessionKeyTests {
    @Test func theDefaultProfileIsEmptyWhateverItIsCalled() {
        let keys = [nil, "", "default", " default "].map { SessionKey(id: "s1", profile: $0) }
        #expect(Set(keys).count == 1)
        #expect(keys[0].profile.isEmpty)
        #expect(keys[0].storageKey == "s1")
    }

    @Test func otherProfilesAreKeptApartEvenWithTheSameSessionID() {
        let scout = SessionKey(id: "s1", profile: "scout")
        #expect(scout != SessionKey(id: "s1", profile: nil))
        #expect(scout.storageKey == "scout/s1")
    }

    @Test func keysStoredBeforeProfilesWereMergedDecodeToTheDefaultProfile() throws {
        let old = try JSONDecoder().decode(SessionKey.self, from: Data(#"{"id":"s1","profile":"default"}"#.utf8))
        let bare = try JSONDecoder().decode(SessionKey.self, from: Data(#"{"id":"s1"}"#.utf8))
        #expect(old == SessionKey(id: "s1", profile: nil))
        #expect(bare == old)
    }

    @Test func summariesReportTheDefaultProfileAsNil() throws {
        let rows = try JSONDecoder().decode(
            [SessionSummary].self,
            from: Data(#"[{"id":"a","profile":"default"},{"id":"b","profile":"scout"},{"id":"c"}]"#.utf8)
        )
        #expect(rows.map(\.profile) == [nil, "scout", nil])
        #expect(SessionKey(id: "x", profile: rows[0].profile) == SessionKey(id: "x", profile: rows[2].profile))
    }
}

@Suite("Agent handle suggestions")
struct AgentHandleSuggestionTests {
    @Test func titlesBecomeHandles() {
        #expect(AgentHandle.suggestedHandle(from: "Research Helper") == "research-helper")
        #expect(AgentHandle.suggestedHandle(from: "  Zoë's  Notes!! ") == "zoe-s-notes")
        #expect(AgentHandle.suggestedHandle(from: "日本語").isEmpty)
        #expect(AgentHandle.suggestedHandle(from: "snake_case 2") == "snake_case-2")
        #expect(AgentHandle.suggestedHandle(from: String(repeating: "a", count: 100)).count == AgentHandle.maxLength)
        #expect(AgentHandle.problem(with: AgentHandle.suggestedHandle(from: "Research Helper")) == nil)
    }

    @Test func duplicatesGetACopyTitle() {
        #expect(AgentHandle.duplicateTitle(of: "Scout") == "Scout Copy")
    }
}
