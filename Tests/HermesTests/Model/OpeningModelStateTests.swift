import Foundation
import HermesCore
import Testing
@testable import Hermes

/// An existing chat opens showing its own model and level from the first frame; nothing flips when the live session answers.
@MainActor
struct OpeningModelStateTests {
    private func snapshots(server: String = UUID().uuidString) -> (ModelSnapshotStore, UserDefaults) {
        let defaults = UserDefaults(suiteName: "OpeningModelStateTests-\(UUID().uuidString)")!
        return (ModelSnapshotStore(server: server, defaults: defaults), defaults)
    }

    @Test func anExistingChatShowsItsListRowsModelBeforeAnythingRuns() {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        let controls = harness.model.modelControls
        // First frame: the row's model, never the account default or an empty pill.
        #expect(controls.model == "anthropic/claude-opus-4.6")
        #expect(controls.pillLabel == "Opus 4.6")
        #expect(harness.model.modelSubtitle == "Opus 4.6")
        // The level is not known yet: the pill holds a placeholder instead of the default word.
        #expect(!controls.isReasoningKnown)
    }

    @Test func aNewChatKnowsItsLevelAtOnce() {
        let harness = ChatHarness(target: .newChat(profile: nil))
        #expect(harness.model.modelControls.isReasoningKnown)
    }

    @Test func whatTheChatShowedLastTimeIsShownFirst() {
        let (store, _) = snapshots()
        store.save(
            ModelControls.Remembered(model: "claude-sonnet-4-6", provider: "anthropic", reasoning: "high", fast: true),
            for: SessionKey(id: "s1", profile: nil)
        )
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history(), modelSnapshots: store)
        let controls = harness.model.modelControls
        #expect(controls.model == "claude-sonnet-4-6")
        #expect(controls.provider == "anthropic")
        #expect(controls.reasoning == .high)
        #expect(controls.isReasoningKnown)
        #expect(controls.fast)
        #expect(harness.model.modelSubtitle == "Sonnet 4.6")
    }

    @Test func theLiveSessionConfirmingTheShownValuesChangesNothing() async {
        let (store, _) = snapshots()
        store.save(
            ModelControls.Remembered(model: "test-model", provider: "p", reasoning: "low", fast: false),
            for: SessionKey(id: "s1", profile: nil)
        )
        let harness = ChatHarness(
            target: .session(Fixture.summary()), history: Fixture.history(), modelSnapshots: store,
            configure: { _, gateway in
            gateway.update { $0.resumeProvider = "p"; $0.resumeReasoning = "low"; $0.resumeFast = false }
        })
        let before = harness.model.modelControls.remembered
        await harness.start()
        #expect(harness.model.modelControls.remembered == before)
        #expect(harness.model.modelSubtitle == "Test Model")
    }

    @Test func aTrulyDifferentLiveValueUpdatesInPlaceAndIsRememberedForNextTime() async {
        let (store, _) = snapshots()
        let harness = ChatHarness(
            target: .session(Fixture.summary()), history: Fixture.history(), modelSnapshots: store,
            configure: { _, gateway in
            gateway.update { $0.resumeProvider = "nous"; $0.resumeReasoning = "low" }
        })
        #expect(harness.model.modelControls.reasoning == nil)
        await harness.start()
        let controls = harness.model.modelControls
        #expect(controls.model == "test-model")
        #expect(controls.reasoning == .low)
        #expect(controls.isReasoningKnown)
        let remembered = store.snapshot(for: SessionKey(id: "s1", profile: nil))
        #expect(remembered == ModelControls.Remembered(model: "test-model", provider: "nous", reasoning: "low", fast: false))

        // The next opening starts from that.
        let again = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history(), modelSnapshots: store)
        #expect(again.model.modelControls.reasoning == .low)
        #expect(again.model.modelSubtitle == "Test Model")
    }

    @Test func aProviderDefaultLevelIsKnownAndRememberedAsSuch() async {
        let (store, _) = snapshots()
        let harness = ChatHarness(
            target: .session(Fixture.summary()), history: Fixture.history(), modelSnapshots: store,
            configure: { _, gateway in
            gateway.update { $0.resumeReasoning = "" }
        })
        await harness.start()
        #expect(harness.model.modelControls.isReasoningKnown)
        #expect(harness.model.modelControls.reasoning == nil)
        #expect(store.snapshot(for: SessionKey(id: "s1", profile: nil))?.reasoning?.isEmpty == true)
    }

    @Test func snapshotsSurviveARestartPerServerAndStayBounded() {
        let (first, defaults) = snapshots(server: "https://a.example")
        let entry = ModelControls.Remembered(model: "m", provider: "p", reasoning: nil, fast: false)
        first.save(entry, for: SessionKey(id: "one", profile: nil))
        #expect(ModelSnapshotStore(server: "https://a.example", defaults: defaults).snapshot(for: SessionKey(id: "one", profile: nil)) == entry)
        #expect(ModelSnapshotStore(server: "https://b.example", defaults: defaults).snapshot(for: SessionKey(id: "one", profile: nil)) == nil)

        for index in 0..<320 {
            first.save(
                ModelControls.Remembered(model: "m\(index)", provider: nil, reasoning: nil, fast: false),
                for: SessionKey(id: "s\(index)", profile: nil)
            )
        }
        #expect(first.snapshot(for: SessionKey(id: "one", profile: nil)) == nil, "the oldest entries make room")
        #expect(first.snapshot(for: SessionKey(id: "s319", profile: nil)) != nil)
    }

    @Test func snapshotsAreKeptPerProfileAndEntriesStoredBeforeProfilesStayTheDefaultAgents() throws {
        let (store, defaults) = snapshots(server: "https://a.example")
        let theirs = ModelControls.Remembered(model: "scout-model", provider: "p", reasoning: "high", fast: false)
        let ours = ModelControls.Remembered(model: "m", provider: "p", reasoning: nil, fast: false)
        store.save(theirs, for: SessionKey(id: "s1", profile: "scout"))
        store.save(ours, for: SessionKey(id: "s1", profile: "default"))
        #expect(store.snapshot(for: SessionKey(id: "s1", profile: "scout")) == theirs)
        #expect(store.snapshot(for: SessionKey(id: "s1", profile: nil)) == ours)

        // An entry written by the build before profiles were merged (bare session id) is the default agent's.
        struct Legacy: Codable { var order: [String]; var entries: [String: ModelControls.Remembered] }
        defaults.set(
            try JSONEncoder().encode(Legacy(order: ["old"], entries: ["old": ours])), forKey: "hermes.model-snapshots.https://legacy.example"
        )
        let migrated = ModelSnapshotStore(server: "https://legacy.example", defaults: defaults)
        #expect(migrated.snapshot(for: SessionKey(id: "old", profile: nil)) == ours)
        #expect(migrated.snapshot(for: SessionKey(id: "old", profile: "scout")) == nil)
    }
}
