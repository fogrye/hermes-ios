import Foundation
import HermesCore
import Testing
@testable import Hermes

/// The entry editor: validation against the file's budget and the store's text rules, and the conflict-safe save.
@MainActor
struct MemoryEntryEditorViewModelTests {
    struct Harness {
        let editor: MemoryEntryEditorViewModel
        let memory: FakeMemory
        let saved: SavedLog
    }

    final class SavedLog {
        var texts: [String] = []
    }

    static let texts = ["Home server is called atlas.", "Prefers metric units.", "Deploy checklist:\n1. test\n2. lint"]

    /// An editor on the entry at `index` of the default agent's MEMORY.md (as the list would hand it over).
    private func makeHarness(index: Int = 1, limit: Int = 2200) async throws -> Harness {
        let memory = FakeMemory()
        memory.seed(Self.texts)
        memory.update { $0.settings[""] = MemorySettings(memoryCharacterLimit: limit) }
        let model = MemoryViewModel(name: "default", memory: memory)
        await model.load()
        let entry = model.entries(in: .memory)[index]
        let editor = model.makeEditor(for: entry)
        let log = SavedLog()
        let chained = editor.onSaved
        editor.onSaved = { text in
            log.texts.append(text)
            chained?(text)
        }
        return Harness(editor: editor, memory: memory, saved: log)
    }

    // MARK: Validation

    @Test func anUntouchedOrOnlyReformattedTextHasNoChanges() async throws {
        let h = try await makeHarness()
        #expect(!h.editor.hasChanges)
        #expect(!h.editor.canSave)
        h.editor.text = "  Prefers metric units.\n\n"
        #expect(!h.editor.hasChanges, "the store trims, so trailing space is no edit")
        h.editor.text = "Prefers imperial units."
        #expect(h.editor.hasChanges)
        #expect(h.editor.canSave)
        #expect(h.editor.problem == nil)
    }

    @Test func anEmptyTextCannotBeSavedAndPointsToDelete() async throws {
        let h = try await makeHarness()
        h.editor.text = " \n "
        #expect(!h.editor.canSave)
        #expect(h.editor.problem == "A memory can't be empty. Delete it instead.")
    }

    @Test func aLineOfOnlyTheDelimiterIsRefusedBecauseItWouldSplitTheEntry() async throws {
        let h = try await makeHarness()
        h.editor.text = "one\n§\ntwo"
        #expect(!h.editor.canSave)
        #expect(h.editor.problem?.contains("§") == true)
        h.editor.text = "one § two"
        #expect(h.editor.canSave)
    }

    @Test func theBudgetCountsTheOtherEntriesAndRefusesAnOverlongText() async throws {
        let others = [Self.texts[0], Self.texts[2]]
        let room = 2200 - MemoryText.characterCount(of: others + [""]) // characters left for this entry
        let h = try await makeHarness()
        h.editor.text = String(repeating: "a", count: room)
        #expect(!h.editor.isOverBudget)
        #expect(h.editor.canSave)
        h.editor.text = String(repeating: "a", count: room + 1)
        #expect(h.editor.isOverBudget)
        #expect(!h.editor.canSave)
        #expect(h.editor.problem == "1 characters over the limit. Shorten the text.")
        #expect(h.editor.projectedUsage.used == 2201)
    }

    // MARK: Opening

    @Test func openingReadsTheWholeEntryAndKeepsWhatTheUserAlreadyTyped() async throws {
        let h = try await makeHarness()
        h.editor.text = "typed"
        await h.editor.refresh()
        #expect(h.editor.text == "typed", "an edit in progress is not replaced")
        #expect(h.memory.calls(prefix: "memoryEntryText").count == 1)
    }

    // MARK: Saving

    @Test func savingStoresTheTrimmedTextAndReportsIt() async throws {
        let h = try await makeHarness()
        h.editor.text = "  Prefers imperial units.\n"
        #expect(await h.editor.save())
        #expect(h.memory.texts() == [Self.texts[0], "Prefers imperial units.", Self.texts[2]])
        #expect(h.saved.texts == ["Prefers imperial units."])
        #expect(h.editor.error == nil)
        #expect(h.editor.conflict == nil)
    }

    @Test func savingAnotherEntryAboveDoesNotCollideBecauseTheServerFindsTheEntryByItsText() async throws {
        let h = try await makeHarness(index: 2)
        // The agent dropped the first entry meanwhile: ours moved up but did not change.
        h.memory.seed([Self.texts[1], Self.texts[2]])
        h.editor.text = "Deploy checklist:\n1. test"
        #expect(await h.editor.save())
        #expect(h.memory.texts() == [Self.texts[1], "Deploy checklist:\n1. test"])
    }

    @Test func theStoresRefusalIsShownAsItIs() async throws {
        let h = try await makeHarness(limit: 200)
        h.memory.update { $0.settings[""] = MemorySettings(memoryCharacterLimit: 60) }
        h.editor.text = String(repeating: "b", count: 40)
        // The editor's own budget check passed (limit 80 at open); the server's is stricter.
        #expect(await h.editor.save() == false)
        #expect(h.editor.error?.hasPrefix("Hermes didn't save the memory. Replacement would put memory at") == true)
        #expect(h.memory.texts() == Self.texts)
    }

    @Test func anOtherFailureIsSaidInTheUsersWords() async throws {
        let h = try await makeHarness()
        h.memory.update { $0.writeError = DashboardError.unreachable("offline") }
        h.editor.text = "x"
        #expect(await h.editor.save() == false)
        #expect(h.editor.error == "Couldn't save the memory. Hermes can't be reached.")
    }

    // MARK: Conflicts

    @Test func anEntryRewrittenElsewhereIsNeverOverwrittenSilently() async throws {
        let h = try await makeHarness()
        h.memory.seed([Self.texts[0], "Prefers metric units and Celsius.", Self.texts[2]])
        h.editor.text = "Prefers imperial units."
        #expect(await h.editor.save() == false)
        #expect(h.memory.texts()[1] == "Prefers metric units and Celsius.", "the server's text is untouched")
        #expect(h.editor.conflict?.theirs?.text == "Prefers metric units and Celsius.")
        #expect(h.saved.texts.isEmpty)
        #expect(h.editor.text == "Prefers imperial units.", "the edit is kept while the user decides")
    }

    @Test func keepMineWritesTheEditOverWhatStandsThereNow() async throws {
        let h = try await makeHarness()
        h.memory.seed([Self.texts[0], "Prefers metric units and Celsius.", Self.texts[2]])
        h.editor.text = "Prefers imperial units."
        _ = await h.editor.save()
        #expect(await h.editor.keepMine())
        #expect(h.memory.texts()[1] == "Prefers imperial units.")
        #expect(h.editor.conflict == nil)
        #expect(h.saved.texts == ["Prefers imperial units."])
    }

    @Test func useTheirsDropsTheEditAndAdoptsTheServersTextAndIdentity() async throws {
        let h = try await makeHarness()
        h.memory.seed([Self.texts[0], "Prefers metric units and Celsius.", Self.texts[2]])
        h.editor.text = "Prefers imperial units."
        _ = await h.editor.save()
        h.editor.adoptTheirs()
        #expect(h.editor.text == "Prefers metric units and Celsius.")
        #expect(!h.editor.hasChanges)
        #expect(h.editor.conflict == nil)

        // The adopted entry can be edited and saved: the editor now holds the new text's identity.
        h.editor.text = "Prefers metric units and Celsius. Never Fahrenheit."
        #expect(await h.editor.save())
        #expect(h.memory.texts()[1] == "Prefers metric units and Celsius. Never Fahrenheit.")
    }

    @Test func anEntryThatIsGoneCannotBeSavedOver() async throws {
        let h = try await makeHarness(index: 2)
        h.memory.seed([Self.texts[0]]) // two entries removed
        h.editor.text = "Deploy checklist: new"
        #expect(await h.editor.save() == false)
        #expect(h.editor.conflict == Conflict(theirs: nil))
        #expect(await h.editor.keepMine() == false, "there is nothing to keep it over")
        #expect(h.memory.texts() == [Self.texts[0]])
        #expect(h.memory.calls(prefix: "updateMemoryEntry").count == 1, "only the first, refused attempt")
    }

    @Test func aSecondChangeDuringKeepMineAsksAgain() async throws {
        let h = try await makeHarness()
        h.memory.seed([Self.texts[0], "Prefers metric units and Celsius.", Self.texts[2]])
        h.editor.text = "Prefers imperial units."
        _ = await h.editor.save()
        // Rewritten once more before "keep mine" lands.
        h.memory.seed([Self.texts[0], "Prefers metric units, Celsius, km.", Self.texts[2]])
        #expect(await h.editor.keepMine() == false)
        #expect(h.editor.conflict?.theirs?.text == "Prefers metric units, Celsius, km.")
        #expect(await h.editor.keepMine())
        #expect(h.memory.texts()[1] == "Prefers imperial units.")
    }

    @Test func aConflictRefreshesTheBudgetFromTheOtherEntries() async throws {
        let h = try await makeHarness()
        let big = String(repeating: "z", count: 1000)
        h.memory.seed([Self.texts[0], "Rewritten elsewhere.", big])
        h.editor.text = "Prefers imperial units."
        _ = await h.editor.save()
        #expect(h.editor.projectedUsage.used == MemoryText.characterCount(of: [Self.texts[0], big, "Prefers imperial units."]))
    }
}

private typealias Conflict = MemoryEntryEditorViewModel.Conflict
