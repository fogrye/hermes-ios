import Foundation
import HermesCore
import Synchronization
import Testing
@testable import Hermes

/// The memory screen's model: what it loads per agent, search, delete, the switches, Clear and the provider choice.
@MainActor
struct MemoryViewModelTests {
    struct Harness {
        let model: MemoryViewModel
        let memory: FakeMemory
        let clock: TestClock
    }

    final class TestClock {
        var date = Date(timeIntervalSince1970: 1_800_000_000)
    }

    private func makeHarness(name: String = "default", staleAfter: TimeInterval = 30) -> Harness {
        let memory = FakeMemory()
        let key: String? = ProfileScope.normalized(name)
        memory.seed(["Home server is called atlas.", "Prefers metric units.", "Café on Hauptstraße is the usual spot."], profile: key)
        memory.seed(["Name: Yurii.", "Dislikes filler."], file: .user, profile: key)
        let clock = TestClock()
        let model = MemoryViewModel(name: name, memory: memory, now: { clock.date }, staleAfter: staleAfter)
        return Harness(model: model, memory: memory, clock: clock)
    }

    // MARK: Loading

    @Test func loadsBothFilesOfTheNamedAgentWithTheirBudgets() async {
        let h = makeHarness(name: "scout")
        await h.model.load()
        let atlas = ["Home server is called atlas.", "Prefers metric units.", "Café on Hauptstraße is the usual spot."]
        #expect(h.model.entries(in: .memory).map(\.text) == atlas)
        #expect(h.model.entries(in: .user).map(\.text) == ["Name: Yurii.", "Dislikes filler."])
        #expect(h.model.usage(of: .user).used == MemoryText.characterCount(of: ["Name: Yurii.", "Dislikes filler."]))
        #expect(h.model.usage(of: .user).limit == 1375)
        #expect(h.model.usage(of: .memory).limit == 2200)
        #expect(h.model.loadState == .loaded)
        #expect(h.model.hasLoaded)
        #expect(h.memory.calls.contains("memoryEntries scout"), "the agent is the request's profile")
        #expect(h.memory.calls.contains("memorySettings scout"))
        #expect(h.memory.calls.contains("memoryStatus scout"))
    }

    @Test func theDefaultAgentIsTheUnscopedProfile() async {
        let h = makeHarness(name: "default")
        await h.model.load()
        #expect(h.memory.calls.contains("memoryEntries -"))
        #expect(h.model.scope == nil)
        #expect(h.model.entries(in: .memory).count == 3)
    }

    @Test func budgetsFollowTheAgentsConfig() async {
        let h = makeHarness()
        h.memory.update { $0.settings[""] = MemorySettings(memoryCharacterLimit: 4000, userCharacterLimit: 900) }
        await h.model.load()
        #expect(h.model.usage(of: .memory).limit == 4000)
        #expect(h.model.usage(of: .user).limit == 900)
    }

    @Test func aFailedFirstLoadSaysWhyAndALaterOneRecovers() async {
        let h = makeHarness()
        h.memory.update { $0.listError = DashboardError.http(status: 500, detail: "boom") }
        await h.model.load()
        #expect(h.model.loadState == .failed("boom"))
        #expect(!h.model.hasLoaded)

        h.memory.update { $0.listError = nil }
        await h.model.load()
        #expect(h.model.loadState == .loaded)
        #expect(h.model.hasLoaded)
    }

    @Test func aRefreshThatFailsBehindShownDataStaysSilent() async {
        let h = makeHarness()
        await h.model.load()
        h.memory.update { $0.listError = DashboardError.unreachable("offline") }
        await h.model.reload()
        #expect(h.model.loadState == .loaded)
        #expect(h.model.entries(in: .memory).count == 3, "what was shown stays")
    }

    @Test func revalidateRefetchesOnlyOnceTheFactsAreOlderThanTheStaleWindow() async {
        let h = makeHarness(staleAfter: 30)
        await h.model.revalidate()
        await h.model.revalidate()
        #expect(h.memory.calls(prefix: "memoryEntries").count == 1)
        h.clock.date = h.clock.date.addingTimeInterval(31)
        await h.model.revalidate()
        #expect(h.memory.calls(prefix: "memoryEntries").count == 2)
    }

    @Test func aLongEntryTheGraphCutIsReadWhole() async {
        let h = makeHarness()
        let long = String(repeating: "word ", count: 400) + "end"
        h.memory.seed(["short", long])
        await h.model.load()
        #expect(h.model.entries(in: .memory).last?.text == long)
        #expect(h.model.usage(of: .memory).used == MemoryText.characterCount(of: ["short", long]))
    }

    @Test func providerStatusAndSettingsAreShownWhenTheyAnswer() async {
        let h = makeHarness()
        h.memory.update {
            $0.status = MemoryStatus(
                active: "retaindb", providers: [MemoryProviderStatus(name: "retaindb", readiness: .needsConfig)]
            )
        }
        await h.model.load()
        #expect(h.model.providerTitle == "retaindb")
        #expect(h.model.providerReadiness == .needsConfig)

        let builtIn = makeHarness()
        await builtIn.model.load()
        #expect(builtIn.model.providerTitle == "Built-in only")
        #expect(builtIn.model.providerReadiness == nil)
    }

    @Test func aStatusThatFailsLeavesTheEntriesAlone() async {
        let h = makeHarness()
        h.memory.update { $0.statusError = DashboardError.http(status: 500, detail: nil) }
        await h.model.load()
        #expect(h.model.loadState == .loaded)
        #expect(h.model.status == nil)
        #expect(h.model.entries(in: .memory).count == 3)
    }

    // MARK: Search

    @Test func searchNeedsEveryWordAndIgnoresCaseAndAccents() async {
        let h = makeHarness()
        await h.model.load()
        #expect(!h.model.isSearching)
        h.model.query = "  "
        #expect(!h.model.isSearching)
        #expect(h.model.visibleEntries(in: .memory).count == 3)

        h.model.query = "METRIC units"
        #expect(h.model.isSearching)
        #expect(h.model.visibleEntries(in: .memory).map(\.text) == ["Prefers metric units."])
        #expect(h.model.visibleEntries(in: .user).isEmpty)
        #expect(h.model.hasMatches)

        h.model.query = "cafe hauptstrasse"
        #expect(h.model.visibleEntries(in: .memory).count == 1, "accents and ß fold")

        h.model.query = "metric atlas"
        #expect(!h.model.hasMatches, "both words have to be in one entry")
    }

    @Test func searchSpansBothFiles() async {
        let h = makeHarness()
        await h.model.load()
        h.model.query = "yurii"
        #expect(h.model.visibleEntries(in: .user).map(\.text) == ["Name: Yurii."])
    }

    // MARK: Delete

    @Test func deleteAsksFirstThenRemovesTheEntryOnTheServer() async throws {
        let h = makeHarness()
        await h.model.load()
        let victim = try #require(h.model.entries(in: .memory).dropFirst().first)
        h.model.requestDelete(victim)
        #expect(h.model.pendingDeletion == victim)
        #expect(h.memory.calls(prefix: "deleteMemoryEntry").isEmpty, "nothing is deleted before the confirmation")

        await h.model.confirmDelete()
        #expect(h.model.pendingDeletion == nil)
        #expect(h.memory.texts() == ["Home server is called atlas.", "Café on Hauptstraße is the usual spot."])
        #expect(h.model.entries(in: .memory).map(\.text) == h.memory.texts())
        #expect(h.model.toast == nil)
    }

    @Test func deleteOfAnEntryThatChangedDeletesNothingAndShowsTheNewText() async throws {
        let h = makeHarness()
        await h.model.load()
        let victim = try #require(h.model.entries(in: .memory).first)
        // The agent rewrote it meanwhile.
        h.memory.seed(["Home server is called atlas and runs Debian.", "Prefers metric units.", "Café on Hauptstraße is the usual spot."])
        h.model.requestDelete(victim)
        await h.model.confirmDelete()

        #expect(h.memory.texts().count == 3, "the rewritten entry was not deleted")
        #expect(h.model.entries(in: .memory).map(\.text) == h.memory.texts(), "the list shows what the server holds")
        #expect(h.model.toast?.style == .error)
        #expect(h.model.toast?.text.contains("changed") == true)
    }

    @Test func aFailedDeleteBringsTheEntryBackWithAToast() async throws {
        let h = makeHarness()
        await h.model.load()
        let victim = try #require(h.model.entries(in: .user).first)
        h.memory.update { $0.writeError = DashboardError.http(status: 500, detail: "disk full") }
        h.model.requestDelete(victim)
        await h.model.confirmDelete()
        #expect(h.model.entries(in: .user).map(\.text) == ["Name: Yurii.", "Dislikes filler."])
        #expect(h.model.toast?.text == "Couldn't delete the memory. disk full")
    }

    @Test func anEntryLeavesTheListAtOnceAndAFetchFromBeforeDoesNotBringItBack() async throws {
        let h = makeHarness()
        await h.model.load()
        let victim = try #require(h.model.entries(in: .memory).first)
        let gate = AsyncGate()
        h.memory.update { $0.deleteGate = gate }
        h.model.requestDelete(victim)
        let deletion = Task { await h.model.confirmDelete() }
        while gate.waiterCount == 0 { await Task.yield() }
        #expect(!h.model.entries(in: .memory).contains(victim), "gone while the request is out")

        // A refresh that captured the list now (still holding the entry) lands while the delete is out.
        await h.model.load()
        #expect(!h.model.entries(in: .memory).contains(victim), "a fetch started during the change never resurrects it")

        gate.open()
        await deletion.value
        #expect(h.model.entries(in: .memory).count == 2)
    }

    // MARK: Switches

    @Test func aSwitchMovesAtOnceAndStaysWhenTheServerAcceptsIt() async {
        let h = makeHarness()
        await h.model.load()
        #expect(h.model.isEnabled(.user))
        await h.model.setEnabled(.user, false)
        #expect(!h.model.isEnabled(.user))
        #expect(h.model.isEnabled(.memory))
        #expect(h.memory.calls.contains("setMemoryFile user false"))
    }

    @Test func aRefusedSwitchMovesBackWithAToast() async {
        let h = makeHarness()
        await h.model.load()
        h.memory.update { $0.writeError = DashboardError.http(status: 403, detail: "read-only") }
        await h.model.setEnabled(.memory, false)
        #expect(h.model.isEnabled(.memory))
        #expect(h.model.toast?.style == .error)
    }

    // MARK: Clear

    @Test func clearAsksFirstThenDeletesTheFileForTheNamedAgent() async {
        let h = makeHarness(name: "scout")
        await h.model.load()
        h.model.requestReset(.user)
        #expect(h.model.pendingReset == .user)
        #expect(h.memory.calls(prefix: "resetMemory").isEmpty)

        await h.model.confirmReset()
        #expect(h.model.pendingReset == nil)
        #expect(h.memory.calls.contains("resetMemory user scout"))
        #expect(h.model.entries(in: .user).isEmpty)
        #expect(h.model.entries(in: .memory).count == 3, "the other file is untouched")
        #expect(h.model.toast?.text == "Cleared USER.md.")
    }

    @Test func aFailedClearSaysSoAndKeepsTheEntries() async {
        let h = makeHarness()
        await h.model.load()
        h.memory.update { $0.writeError = DashboardError.http(status: 500, detail: "nope") }
        h.model.requestReset(.memory)
        await h.model.confirmReset()
        #expect(h.model.entries(in: .memory).count == 3)
        #expect(h.model.toast?.style == .error)
    }

    // MARK: Provider

    @Test func selectingAProviderRefreshesTheStatusAndTheConfig() async {
        let h = makeHarness()
        h.memory.update { $0.status = MemoryStatus(providers: [MemoryProviderStatus(name: "retaindb")]) }
        await h.model.load()
        await h.model.selectProvider("retaindb")
        #expect(h.memory.state.withLock { $0.selected } == ["retaindb"])
        #expect(h.model.status?.active == "retaindb")
        #expect(h.model.providerTitle == "retaindb")
        #expect(h.model.toast?.text == "Using retaindb.")

        await h.model.selectProvider("")
        #expect(h.model.providerTitle == "Built-in only")
    }

    @Test func aRefusedProviderShowsTheServersReason() async {
        let h = makeHarness()
        h.memory.update { $0.providerError = DashboardError.http(status: 400, detail: "Memory provider 'x' is not ready (needs config).") }
        await h.model.selectProvider("x")
        #expect(h.model.toast?.text == "Memory provider 'x' is not ready (needs config).")
        #expect(h.model.toast?.style == .error)
    }

    // MARK: Editors

    @Test func theEditorKnowsItsPositionAndTheBudgetLeftByTheOtherEntries() async throws {
        let h = makeHarness()
        await h.model.load()
        let entry = try #require(h.model.entries(in: .memory).dropFirst().first)
        let editor = h.model.makeEditor(for: entry)
        #expect(editor.text == "Prefers metric units.")
        #expect(editor.file == .memory)
        let others = ["Home server is called atlas.", "Café on Hauptstraße is the usual spot."]
        #expect(editor.projectedUsage.used == MemoryText.characterCount(of: others + ["Prefers metric units."]))
    }

    @Test func aSavedEditShowsAtOnceAndTheListRefetches() async throws {
        let h = makeHarness()
        await h.model.load()
        let entry = try #require(h.model.entries(in: .memory).first)
        let editor = h.model.makeEditor(for: entry)
        editor.text = "Home server is called nas."
        #expect(await editor.save())
        #expect(h.model.toast?.text == "Memory saved.")
        // The refetch is a task the save started; wait for it by reloading.
        await h.model.reload()
        #expect(h.model.entries(in: .memory).first?.text == "Home server is called nas.")
        #expect(h.memory.texts().first == "Home server is called nas.")
    }
}
