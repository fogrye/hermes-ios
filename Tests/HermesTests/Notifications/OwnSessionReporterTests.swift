import Foundation
import HermesCore
import Testing
@testable import Hermes

@Suite("Own chat reports")
@MainActor
struct OwnSessionReporterTests {
    private struct Rig {
        var reporter: OwnSessionReporter
        var service: FakeNotificationService
        var defaults: UserDefaults
    }

    private func make(
        defaults: UserDefaults = TestDefaults.make(),
        service: FakeNotificationService = FakeNotificationService(),
        noService: Bool = false,
        now: @escaping @Sendable () -> Date = Date.init
    ) -> Rig {
        let reporter = OwnSessionReporter(
            service: noService ? nil : service, deviceID: "D1",
            store: PerServerDefaults(prefix: "own.", server: "srv", defaults: defaults), sleep: { _ in }, now: now
        )
        return Rig(reporter: reporter, service: service, defaults: defaults)
    }

    @Test func aChatIsReportedAtOnceWithTheStoredSessionID() async {
        let rig = make()
        rig.reporter.report("s1")
        #expect(await eventually { rig.service.reports == [["s1"]] })
        rig.reporter.stop()
    }

    @Test func reportsMadeWhileOneIsInFlightGoOutTogetherAndNothingIsSentTwice() async {
        let rig = make()
        rig.reporter.report("s1")
        rig.reporter.report("s2")
        rig.reporter.report("s3")
        rig.reporter.report("s2")
        #expect(await eventually { rig.service.reports.flatMap { $0 }.count == 3 })
        #expect(Set(rig.service.reports.flatMap { $0 }) == ["s1", "s2", "s3"])
        rig.reporter.report("s1")
        rig.reporter.report("s3")
        await Task.yield()
        #expect(rig.service.reports.flatMap { $0 }.count == 3, "a chat reported a moment ago is not sent again")
        rig.reporter.stop()
    }

    @Test func aChatIsRenewedOnTheServerAfterAWhile() async {
        let clock = FixedClock()
        let rig = make(now: { clock.now })
        rig.reporter.report("s1")
        #expect(await eventually { rig.service.reports.count == 1 })
        clock.now = clock.now.addingTimeInterval(OwnSessionReporter.renewAfter + 1)
        rig.reporter.report("s1")
        #expect(await eventually { rig.service.reports.count == 2 })
        rig.reporter.stop()
    }

    @Test func aChatReportedAgainWhileItsReportIsOnTheWayIsNeitherLostNorDoubled() async {
        let clock = FixedClock()
        let service = FakeNotificationService()
        service.update { $0.holdNextReport = true }
        let rig = make(service: service, now: { clock.now })
        rig.reporter.report("s1")
        #expect(await eventually { service.isHoldingReport })
        rig.reporter.report("s1")
        service.releaseReport()
        #expect(await eventually { service.reports.count == 1 })
        await Task.yield()
        #expect(service.reports == [["s1"]], "a report a moment ago is still recent while it is on the way")

        service.update { $0.holdNextReport = true }
        clock.now = clock.now.addingTimeInterval(OwnSessionReporter.renewAfter + 1)
        rig.reporter.report("s1")
        #expect(await eventually { service.isHoldingReport })
        clock.now = clock.now.addingTimeInterval(OwnSessionReporter.renewAfter + 1)
        rig.reporter.report("s1")
        service.releaseReport()
        #expect(await eventually { service.reports.count == 3 }, "a renewal due while one is on the way goes out after it")
        rig.reporter.stop()
    }

    /// The plugin counts one entry per message: unlike a chat's renewal, a send is never held back or folded together.
    @Test func everyMessageIsSentAsItsOwnEntryAndNeverThrottled() async {
        let rig = make()
        rig.reporter.sent("s1")
        #expect(await eventually { rig.service.sends == [["s1"]] })
        rig.reporter.sent("s1")
        rig.reporter.sent("s2")
        rig.reporter.sent("s1")
        #expect(await eventually { rig.service.sends.flatMap { $0 } == ["s1", "s1", "s2", "s1"] })
    }

    @Test func sendsThatFailAreTriedAgainInTheOrderTheyWereMade() async {
        let service = FakeNotificationService()
        service.update { $0.failReports = 1; $0.holdNextReport = true }
        let rig = make(service: service)
        rig.reporter.sent("s1")
        #expect(await eventually { service.isHoldingReport })
        rig.reporter.sent("s2")
        rig.reporter.sent("s1")
        service.releaseReport()
        #expect(await eventually { service.sends.flatMap { $0 } == ["s1", "s2", "s1"] })
    }

    @Test func knownChatsAreNotSends() async {
        let defaults = TestDefaults.make()
        make(defaults: defaults).reporter.report("old")
        let rig = make(defaults: defaults)
        rig.reporter.resendKnown()
        #expect(await eventually { rig.service.reports == [["old"]] })
        #expect(rig.service.sends == [[]])
    }

    @Test func aFailedReportIsTriedAgain() async {
        let service = FakeNotificationService()
        service.update { $0.failReports = 2 }
        let rig = make(service: service)
        rig.reporter.report("s1")
        #expect(await eventually { rig.service.reports == [["s1"]] })
        #expect(rig.service.calls.filter { $0 == "own-sessions" }.count == 3)
        rig.reporter.stop()
    }

    @Test func aPluginWithoutTheRouteIsAskedOnceAndThenLeftAlone() async {
        let service = FakeNotificationService()
        service.update { $0.acceptsReports = false }
        let rig = make(service: service)
        rig.reporter.report("s1")
        #expect(await eventually { rig.service.calls.contains("own-sessions") })
        rig.reporter.report("s2")
        rig.reporter.resendKnown()
        await Task.yield()
        #expect(rig.service.calls.filter { $0 == "own-sessions" }.count == 1)
        rig.reporter.stop()
    }

    @Test func aServerThatCannotCarryThePluginIsNeverTalkedTo() async {
        let rig = make(noService: true)
        rig.reporter.report("s1")
        rig.reporter.resendKnown()
        await Task.yield()
        #expect(rig.service.calls.isEmpty)
    }

    @Test func anEmptyIDIsNeverReported() async {
        let rig = make()
        rig.reporter.report("")
        await Task.yield()
        #expect(rig.service.calls.isEmpty)
    }

    @Test func theChatsAreRememberedAndToldAgainWhenTheRegistrationIsMadeAnew() async {
        let first = make()
        first.reporter.report("s1")
        first.reporter.report("s2")
        #expect(await eventually { first.service.reports.flatMap { $0 }.count == 2 })
        first.reporter.stop()

        // A new launch (or a server that lost its list): a fresh reporter on the same defaults knows both chats.
        let second = make(defaults: first.defaults)
        second.reporter.resendKnown()
        #expect(await eventually { second.service.reports.flatMap { $0 }.count == 2 })
        #expect(Set(second.service.reports.flatMap { $0 }) == ["s1", "s2"])
        second.reporter.stop()
    }

    @Test func manyChatsAreSentInBatchesTheServerAccepts() async {
        let defaults = TestDefaults.make()
        let seed = make(defaults: defaults)
        for index in 0..<250 { seed.reporter.report("s\(index)") }
        #expect(await eventually { seed.service.reports.flatMap { $0 }.count == 250 })
        seed.reporter.stop()

        let rig = make(defaults: defaults)
        rig.reporter.resendKnown()
        #expect(await eventually { rig.service.reports.flatMap { $0 }.count == 250 })
        #expect(rig.service.reports.allSatisfy { $0.count <= OwnSessions.batchLimit })
        rig.reporter.stop()
    }

    @Test func onlyTheNewestChatsAreRemembered() async {
        let defaults = TestDefaults.make()
        let seed = make(defaults: defaults)
        for index in 0..<(OwnSessionReporter.remembered + 20) { seed.reporter.report("s\(index)") }
        seed.reporter.stop()
        let stored = PerServerDefaults<[String]>(prefix: "own.", server: "srv", defaults: defaults).load()
        #expect(stored?.count == OwnSessionReporter.remembered)
        #expect(stored?.last == "s\(OwnSessionReporter.remembered + 19)" && stored?.contains("s0") == false)
    }

    @Test func aStoppedReporterSendsNothing() async {
        let rig = make()
        rig.reporter.stop()
        rig.reporter.report("s1")
        await Task.yield()
        #expect(rig.service.calls.isEmpty)
    }
}

private final class FixedClock: @unchecked Sendable {  // guarded by `lock`
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
