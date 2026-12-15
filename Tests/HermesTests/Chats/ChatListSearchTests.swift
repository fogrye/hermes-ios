import Foundation
import HermesCore
import Testing
@testable import Hermes

struct ChatSearchWordsTests {
    @Test func everyWordHasToOccurInOneOfTheTextsInAnyOrderIgnoringCaseAndAccents() {
        let fields = ["Café résumé", "Scout", "A note about the Kyiv trip"]
        #expect(ChatSearch.matches(words: ChatSearch.words("CAFE resume"), in: fields))
        #expect(ChatSearch.matches(words: ChatSearch.words("trip scout"), in: fields), "words of different texts, in any order")
        #expect(ChatSearch.matches(words: ChatSearch.words("  kyi   "), in: fields), "a part of a word")
        #expect(!ChatSearch.matches(words: ChatSearch.words("cafe paris"), in: fields), "one word missing: no match")
        #expect(ChatSearch.matches(words: [], in: fields))
    }

    @Test func otherScriptsFoldTheWayTheServersIndexDoes() {
        #expect(ChatSearch.matches(words: ["київ"], in: ["Київ маршрут"]))
        #expect(ChatSearch.matches(words: ["КИЇВ"], in: ["Київ маршрут"]), "case of a non-Latin script")
        #expect(ChatSearch.matches(words: ["маршр"], in: ["Київ маршрут"]))
        #expect(ChatSearch.matches(words: ["天気"], in: ["東京の天気について"]), "the middle of an unspaced run")
        #expect(ChatSearch.matches(words: ["ｔｏｋｙｏ"], in: ["Tokyo"]), "full-width letters")
    }

    @Test func marksSitOnEveryWordAndMergeWhereTheyTouch() {
        let text = "Plan the trip to Lisbon, then the Lisbon trip"
        func marked(_ query: String) -> [String] {
            ChatListViewModel.highlightRanges(in: text, query: query).map { String(text[$0]) }
        }
        #expect(marked("lisbon trip") == ["trip", "Lisbon", "Lisbon", "trip"])
        #expect(marked("trip tri") == ["trip", "trip"], "overlapping words are one mark")
        #expect(marked("   ").isEmpty)
    }

    @Test func idsCountOnlyForAWordLongEnoughToBeAPastedOne() {
        let session = SessionSummary(id: "20261209_000424_955c98", title: "Plan")
        func found(_ word: String) -> Bool {
            ChatSearch.matches(words: [word], in: ChatSearch.fields(of: session, words: [word], extra: []))
        }
        #expect(!found("955"), "three characters would match half the list")
        #expect(found("955c98"))
    }

    @Test func aResultSaysWhyItMatchedWhenItsOwnTextsDoNot() {
        let found = SessionSummary(
            id: "a", title: "Notes", preview: "Sure. Here is a short answer.",
            matchSnippet: "remember the quokka paperwork", matchRole: "user"
        )
        let last = ChatPreview(text: "Sure. Here is a short answer.", fromUser: false)
        let said = ChatSearch.resultPreview(for: found, last: last, words: ["quokka"])
        #expect(said == ChatPreview(text: "remember the quokka paperwork", fromUser: true))
        #expect(ChatSearch.resultPreview(for: found, last: last, words: ["notes"]) == last, "the title shows it")
        #expect(ChatSearch.resultPreview(for: found, last: last, words: ["short"]) == last, "the line under it shows it")
        #expect(ChatSearch.resultPreview(for: found.withoutSearchMatch, last: last, words: ["quokka"]) == last, "no snippet, no change")
    }
}

@MainActor
struct ChatListSearchTests {
    @MainActor struct Harness {
        let model: ChatListViewModel
        let dashboard: FakeDashboard
        let sleeper: ManualSleeper
    }

    private func makeHarness(sessions: [SessionSummary], agents: [String] = []) async -> Harness {
        let dashboard = FakeDashboard()
        dashboard.update { $0.sessionsResult = .success(SessionPage(sessions: sessions, total: sessions.count)) }
        let sleeper = ManualSleeper()
        let model = ChatListViewModel(
            dashboard: dashboard, gateway: FakeGateway(), pins: .isolated(), sleep: sleeper.sleep, now: { testNow },
            calendar: .testUTC
        )
        model.agentProfiles = { agents }
        await model.loadIfNeeded()
        return Harness(model: model, dashboard: dashboard, sleeper: sleeper)
    }

    /// Types `text` and lets the debounce elapse, so the agents are asked.
    private func search(_ text: String, in h: Harness) async {
        h.model.searchText = text
        #expect(await eventually { h.sleeper.pendingCount == 1 })
        h.sleeper.releaseAll()
    }

    @Test func aChatIsFoundByItsAgentProjectAndLastMessageNotOnlyByItsTitle() async {
        let h = await makeHarness(sessions: [
            makeSession("a", title: "Plan"), makeSession("b", title: "Other"), makeSession("c", title: "Third"),
        ])
        h.model.searchFields = { session in
            switch session.id {
            case "a": ["Scout", "infra"]
            case "b": ["Hermes", "kitchen", "We agreed on the quokka budget"]
            default: ["Hermes"]
            }
        }
        h.model.searchText = "scout"
        #expect(h.model.visibleSessions.map(\.id) == ["a"], "the agent's name")
        h.model.searchText = "INFRA"
        #expect(h.model.visibleSessions.map(\.id) == ["a"], "the project")
        h.model.searchText = "quokka budget"
        #expect(h.model.visibleSessions.map(\.id) == ["b"], "words of the last message the row shows")
        h.model.searchText = "plan scout"
        #expect(h.model.visibleSessions.map(\.id) == ["a"], "a title word and the agent together")
        h.model.searchText = "plan kitchen"
        #expect(h.model.visibleSessions.isEmpty)
    }

    @Test func aTitleMatchBeyondTheFirstPageIsFoundAndTheSearchEndsWhenTheRestHasLoaded() async {
        let h = await makeHarness(sessions: [makeSession("a", title: "Plan")])
        h.dashboard.update {
            $0.sessionsResult = .success(SessionPage(sessions: [makeSession("a", title: "Plan")], total: 100))
            $0.sessionsByOffset[40] = .success(SessionPage(
                sessions: [makeSession("b", title: "Other"), makeSession("c", title: "Needle chat", hoursAgo: 900)], total: 100
            ))
        }
        await h.model.refresh()
        #expect(h.model.sessions.map(\.id) == ["a"])
        await search("needle", in: h)
        #expect(await eventually { h.model.visibleSessions.map(\.id) == ["c"] })
        #expect(await eventually { !h.model.isSearchingServer })
    }

    @Test func aSearchIsFoundByAWordOfItsFolderAndBranchToo() async {
        var branch = makeSession("a", title: "Plan")
        branch.cwd = "/work/tools/pipeline"
        branch.gitBranch = "feature/retry"
        let h = await makeHarness(sessions: [branch, makeSession("b", title: "Other")])
        h.model.searchText = "pipeline"
        #expect(h.model.visibleSessions.map(\.id) == ["a"])
        h.model.searchText = "retry"
        #expect(h.model.visibleSessions.map(\.id) == ["a"])
    }

    @Test func theServersAnswerBringsItsSnippetToTheRowEvenForAChatTheListHasLoaded() async {
        let h = await makeHarness(sessions: [makeSession("a", title: "Notes", preview: "Sure."), makeSession("b", title: "Other")])
        let hit = SessionSummary(id: "a", title: "Notes", matchSnippet: "the quokka paperwork", matchRole: "user")
        let old = SessionSummary(id: "old", title: "Old chat", matchSnippet: "quokka again", matchRole: "assistant")
        h.dashboard.update { $0.searchResult = .success([hit, old]) }
        await search("quokka", in: h)
        #expect(await eventually { h.model.visibleSessions.count == 2 })
        let rows = Dictionary(uniqueKeysWithValues: h.model.visibleSessions.map { ($0.id, $0) })
        #expect(rows["a"]?.matchSnippet == "the quokka paperwork", "the loaded row takes the snippet")
        #expect(rows["a"]?.preview == "Sure.", "and is the loaded row otherwise")
        #expect(rows["old"]?.matchRole == "assistant")
        #expect(h.model.sessions.allSatisfy { $0.matchSnippet == nil }, "the list itself never carries one")
    }

    @Test func aSlowAgentDoesNotHoldBackTheOthersAndTheSearchEndsWithTheLastAnswer() async {
        let h = await makeHarness(sessions: [], agents: ["scout"])
        let mine = makeSession("d1", title: "Mine xylo")
        let theirs = SessionSummary(id: "s1", title: "Scout xylo", profile: "scout", isDefaultProfile: false, lastActive: testNow)
        let gate = AsyncGate()
        h.dashboard.update {
            $0.searchByProfile = ["": .success([mine]), "scout": .success([theirs])]
            $0.searchGates = ["scout": gate]
        }
        await search("xylo", in: h)
        #expect(await eventually { h.model.visibleSessions.map(\.id) == ["d1"] }, "the default agent's answer is shown at once")
        #expect(h.model.isSearchingServer, "still waiting for the slow one")
        #expect(!h.model.searchFailed)
        gate.open()
        #expect(await eventually { !h.model.isSearchingServer })
        #expect(h.model.visibleSessions.map(\.id) == ["d1", "s1"])
    }

    @Test func aSearchNobodyAnswersHasFailedAndRetryAsksAgain() async {
        let h = await makeHarness(sessions: [makeSession("a", title: "Alpha")], agents: ["scout"])
        h.dashboard.update {
            $0.searchByProfile = ["": .failure(DashboardError.unreachable("down")), "scout": .failure(DashboardError.unreachable("down"))]
        }
        await search("alp", in: h)
        #expect(await eventually { !h.model.isSearchingServer })
        #expect(h.model.searchFailed)
        #expect(h.model.visibleSessions.map(\.id) == ["a"], "what is loaded still matches")

        h.dashboard.update { $0.searchByProfile = [:]; $0.searchResult = .success([makeSession("old", title: "Alpine")]) }
        h.model.retrySearch()
        #expect(!h.model.searchFailed)
        #expect(h.model.isSearchingServer)
        #expect(await eventually { h.model.visibleSessions.contains { $0.id == "old" } })
        #expect(await eventually { !h.model.searchFailed && !h.model.isSearchingServer })
        #expect(h.sleeper.requestedDurations.count == 1, "a retry asks at once: no debounce")
    }

    @Test func anAnswerFromOneAgentIsNoFailureEvenWhenTheOtherDoesNotAnswer() async {
        let h = await makeHarness(sessions: [], agents: ["scout"])
        h.dashboard.update {
            $0.searchByProfile = ["": .success([makeSession("d1", title: "Mine")]), "scout": .failure(DashboardError.unreachable("down"))]
        }
        await search("mine", in: h)
        #expect(await eventually { !h.model.isSearchingServer })
        #expect(!h.model.searchFailed)
        #expect(h.model.visibleSessions.map(\.id) == ["d1"])
    }

    @Test func clearingTheQueryListsEveryChatAtOnceAndAnAnswerStillOnItsWayIsDropped() async {
        let h = await makeHarness(sessions: [
            makeSession("a", title: "Alpha"), makeSession("b", title: "Beta"), makeSession("c", title: "Gamma"),
        ])
        let gate = AsyncGate()
        h.dashboard.update { $0.searchResult = .success([makeSession("old", title: "Alpine")]); $0.searchGates = ["": gate] }
        await search("alp", in: h)
        #expect(await eventually { h.dashboard.calls.contains("search(alp)") })
        #expect(h.model.visibleSessions.map(\.id) == ["a"])

        h.model.searchText = ""
        #expect(h.model.visibleSessions.map(\.id) == ["a", "b", "c"], "every chat, at once")
        #expect(!h.model.isSearching && !h.model.isSearchingServer && !h.model.searchFailed)
        gate.open()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(h.model.visibleSessions.map(\.id) == ["a", "b", "c"], "the answer to the old query shows nothing")
        #expect(!h.model.isSearchingServer)
    }

    @Test func aNewKeystrokeLeavesNoRowOfTheOldQueryBehindAndAFailureIsForgotten() async {
        let h = await makeHarness(sessions: [makeSession("a", title: "Alpha")])
        h.dashboard.update { $0.searchResult = .failure(DashboardError.unreachable("down")) }
        await search("alp", in: h)
        #expect(await eventually { h.model.searchFailed })
        h.model.searchText = "alph"
        #expect(!h.model.searchFailed, "typing again clears the notice until that query has been asked")
        #expect(h.model.isSearchingServer)
        h.model.searchText = ""
        #expect(!h.model.isSearchingServer && !h.model.searchFailed)
    }

    @Test func theStatusSaysWhenMoreChatsMayExistAndWhenOnlyTheLoadedOnesWereSearched() {
        let rows = (0..<3).map { makeSession("r\($0)") }
        #expect(ChatListViewModel.searchStatus(rows: rows, searching: false, limit: 3) == "3+ chats · 1 agent")
        #expect(ChatListViewModel.searchStatus(rows: rows, searching: false, limit: 4) == "3 chats · 1 agent")
        #expect(ChatListViewModel.searchStatus(rows: rows, searching: false, failed: true) == "3 chats · 1 agent · loaded chats only")
    }

    @Test func interleavingKeepsEachAgentsOwnRankAndTheLimit() {
        let one = ["a", "b", "c"].map { makeSession($0) }
        let two = ["x", "y"].map { makeSession($0) }
        #expect(ChatSearch.interleaved([one, two], limit: 10).map(\.id) == ["a", "x", "b", "y", "c"])
        #expect(ChatSearch.interleaved([one, two], limit: 3).map(\.id) == ["a", "x", "b"])
        #expect(ChatSearch.interleaved([], limit: 3).isEmpty)
    }
}
