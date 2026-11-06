import Foundation
import HermesCore
import Testing
@testable import Hermes

/// A provider's page: the form it builds from the server's fields, what it sends, and Use / Save and Use.
@MainActor
struct MemoryProviderViewModelTests {
    static let fields = [
        MemoryProviderField(key: "api_key", label: "Api Key", kind: .secret, isRequired: true, isSet: false),
        MemoryProviderField(
            key: "mode", label: "Mode", kind: .select, value: "cloud",
            options: [.init(value: "cloud", label: "Cloud"), .init(value: "local", label: "Local")]
        ),
        MemoryProviderField(key: "url", label: "URL", kind: .text, value: "http://localhost", condition: ["mode": "local"]),
        MemoryProviderField(key: "sync", label: "Sync", kind: .boolean, value: "true"),
        MemoryProviderField(key: "limit", label: "Limit", kind: .integer, value: "5"),
    ]

    private func makeModel(
        readiness: MemoryProviderStatus.Readiness = .needsConfig, active: Bool = false
    ) -> (model: MemoryProviderViewModel, memory: FakeMemory, changed: ChangeCounter) {
        let memory = FakeMemory()
        memory.update {
            $0.providerConfig = MemoryProviderConfig(name: "retaindb", label: "Retaindb", fields: Self.fields)
            $0.status = MemoryStatus(providers: [MemoryProviderStatus(name: "retaindb", readiness: readiness)])
        }
        let model = MemoryProviderViewModel(
            provider: MemoryProviderStatus(name: "retaindb", readiness: readiness), active: active, profile: "scout", memory: memory
        )
        let changed = ChangeCounter()
        model.onChanged = { changed.count += 1 }
        return (model, memory, changed)
    }

    final class ChangeCounter {
        var count = 0
    }

    @Test func theFormStartsFromTheStoredValuesAndNeverFromASecret() async {
        let (model, memory, _) = makeModel()
        await model.load()
        #expect(model.loadState == .loaded)
        #expect(model.title == "Retaindb")
        #expect(model.values["mode"] == "cloud")
        #expect(model.values["sync"] == "true")
        #expect(model.values["api_key"] == nil)
        #expect(memory.calls == ["memoryProviderConfig retaindb"])
    }

    @Test func aFieldThatDependsOnAnotherAppearsWhenItsConditionHolds() async {
        let (model, _, _) = makeModel()
        await model.load()
        #expect(model.visibleFields.map(\.key) == ["api_key", "mode", "sync", "limit"])
        model.values["mode"] = "local"
        #expect(model.visibleFields.map(\.key) == ["api_key", "mode", "url", "sync", "limit"])
    }

    @Test func aFormThatFailsToLoadSaysWhyAndCannotBeSaved() async {
        let (model, memory, _) = makeModel()
        memory.update { $0.providerError = DashboardError.http(status: 500, detail: "plugin crashed") }
        await model.load()
        #expect(model.loadState == .failed("plugin crashed"))
        #expect(!model.canSave)
    }

    @Test func saveAndUseSendsTypedValuesAndOnlyATypedSecret() async {
        let (model, memory, changed) = makeModel()
        await model.load()
        model.values["api_key"] = "sk-1"
        model.values["limit"] = "12"
        model.values["sync"] = "false"
        model.values["url"] = "http://ignored" // hidden while mode is "cloud"
        #expect(await model.saveAndUse())

        let saved = memory.state.withLock { $0.saved }
        #expect(saved.count == 1)
        #expect(saved[0].name == "retaindb")
        #expect(saved[0].values == [
            "api_key": .string("sk-1"), "mode": .string("cloud"), "sync": .bool(false), "limit": .number(12),
        ])
        #expect(model.isActive)
        #expect(model.notice == "Saved. Using retaindb.")
        #expect(model.values["api_key"] == nil, "the typed secret is not kept in the form")
        #expect(changed.count == 1)
    }

    @Test func anUntypedSecretIsLeftOutSoTheStoredOneStays() async {
        let (model, memory, _) = makeModel(readiness: .ready, active: true)
        await model.load()
        #expect(await model.saveAndUse())
        #expect(memory.state.withLock { $0.saved }[0].values["api_key"] == nil)
    }

    @Test func aRefusedSaveShowsTheServersReasonAndStillRefreshes() async {
        let (model, memory, changed) = makeModel()
        await model.load()
        let refusal = "Memory provider 'retaindb' is not ready (needs config)."
        memory.update { $0.providerError = DashboardError.http(status: 400, detail: refusal) }
        #expect(await model.saveAndUse() == false)
        #expect(model.error == "Memory provider 'retaindb' is not ready (needs config).")
        #expect(!model.isActive)
        #expect(changed.count == 1, "the Memory screen re-reads the status: the values may be stored")
    }

    @Test func aReadyProviderCanBeUsedAsItIsAndSwitchedOff() async {
        let (model, memory, changed) = makeModel(readiness: .ready)
        await model.load()
        #expect(model.canUseAsIs)
        #expect(await model.use())
        #expect(model.isActive)
        #expect(!model.canUseAsIs)
        #expect(memory.state.withLock { $0.selected } == ["retaindb"])

        #expect(await model.deactivate())
        #expect(!model.isActive)
        #expect(memory.state.withLock { $0.selected } == ["retaindb", ""])
        #expect(changed.count == 2)
    }

    @Test func aProviderThatCannotLoadExplainsWhat() {
        let missing = MemoryProviderStatus(name: "byterover", readiness: .unavailable, externalDependencies: ["brv"])
        let model = MemoryProviderViewModel(provider: missing, active: false, profile: nil, memory: FakeMemory())
        #expect(model.unavailableReason == "Needs brv on the Hermes host.")
        #expect(!model.canUseAsIs)
        #expect(!model.canSave)

        let off = MemoryProviderViewModel(
            provider: MemoryProviderStatus(name: "x", readiness: .unavailable), active: false, profile: nil, memory: FakeMemory()
        )
        #expect(off.unavailableReason?.hasPrefix("Not available") == true)
        let gone = MemoryProviderViewModel(
            provider: MemoryProviderStatus(name: "y", readiness: .missing), active: true, profile: nil, memory: FakeMemory()
        )
        #expect(gone.unavailableReason?.contains("not installed") == true)
        let ready = MemoryProviderViewModel(provider: MemoryProviderStatus(name: "z"), active: false, profile: nil, memory: FakeMemory())
        #expect(ready.unavailableReason == nil)
    }

    @Test func theMemoryScreenFeedsAProviderPageTheNewestStatus() async {
        let (model, _, _) = makeModel()
        model.update(provider: MemoryProviderStatus(name: "retaindb", readiness: .ready), active: true)
        #expect(model.provider.readiness == .ready)
        #expect(model.isActive)
    }
}
