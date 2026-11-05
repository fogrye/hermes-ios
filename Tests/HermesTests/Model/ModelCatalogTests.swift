import Foundation
import HermesCore
import Synchronization
import Testing
@testable import Hermes

@MainActor
struct ModelCatalogTests {
    @Test func loadsOnceAndReusesTheCopyUntilItGoesStale() async {
        let dashboard = FakeDashboard()
        let clock = Mutex(Date(timeIntervalSince1970: 1_000))
        let catalog = ModelCatalog(dashboard: dashboard, now: { clock.withLock { $0 } }, staleAfter: 300)

        await catalog.load(profile: nil)
        await catalog.load(profile: nil)
        #expect(dashboard.calls.filter { $0 == "modelOptions" }.count == 1)
        #expect(catalog.options(for: nil)?.authenticatedProviders.map(\.slug) == ["nous", "anthropic"])

        clock.withLock { $0 = Date(timeIntervalSince1970: 1_301) }
        await catalog.load(profile: nil)
        #expect(dashboard.calls.filter { $0 == "modelOptions" }.count == 2)

        await catalog.load(profile: nil, force: true)
        #expect(dashboard.calls.filter { $0 == "modelOptions" }.count == 3)
    }

    @Test func simultaneousAsksShareOneRequest() async {
        let dashboard = FakeDashboard()
        let gate = AsyncGate()
        dashboard.update { $0.modelOptionsGate = gate }
        let catalog = ModelCatalog(dashboard: dashboard)

        let first = Task { await catalog.load(profile: nil) }
        #expect(await eventually { catalog.isLoading(nil) })
        let second = Task { await catalog.load(profile: nil) }
        await drainMainActor()  // the second ask has joined the load in flight (or started its own: then two waiters)
        #expect(await eventually { gate.waiterCount >= 1 })
        #expect(gate.waiterCount == 1, "one request is parked at the gate")
        gate.open()
        await first.value
        await second.value
        #expect(dashboard.calls.filter { $0 == "modelOptions" }.count == 1)
        #expect(!catalog.isLoading(nil))
    }

    @Test func profilesAreSeparate() async {
        let dashboard = FakeDashboard()
        let catalog = ModelCatalog(dashboard: dashboard)
        await catalog.load(profile: nil)
        #expect(catalog.options(for: "work") == nil)
        await catalog.load(profile: "work")
        #expect(catalog.options(for: "work") != nil)
        #expect(dashboard.calls.filter { $0 == "modelOptions" }.count == 2)
    }

    @Test func aFailureIsFlaggedAndKeepsWhatWasThere() async {
        let dashboard = FakeDashboard()
        let catalog = ModelCatalog(dashboard: dashboard)
        dashboard.update { $0.modelOptionsResult = .failure(DashboardError.unreachable("x")) }
        await catalog.load(profile: nil)
        #expect(catalog.hasFailed(nil))
        #expect(catalog.options(for: nil) == nil)

        dashboard.update { $0.modelOptionsResult = .success(FakeDashboard.sampleModelOptions) }
        await catalog.load(profile: nil)
        #expect(!catalog.hasFailed(nil))
        #expect(catalog.options(for: nil) != nil)

        dashboard.update { $0.modelOptionsResult = .failure(DashboardError.http(status: 500, detail: nil)) }
        await catalog.load(profile: nil, force: true)
        #expect(catalog.hasFailed(nil))
        #expect(catalog.options(for: nil) != nil, "the older copy stays usable")
    }
}
