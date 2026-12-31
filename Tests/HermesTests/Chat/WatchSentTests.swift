import Foundation
import HermesCore
import Testing
@testable import Hermes
@testable import HermesWatchKit

/// What is said into the Watch counts as sent from this phone: the Watch reports it under the phone's device id, or the
/// server would keep quiet about its turns.
@MainActor
@Suite("Watch messages are reported as sent")
struct WatchSentTests {
    private final class Log {
        var sent: [String] = []
    }

    @Test func aSpokenMessageIsReportedOnceItWentOut() async throws {
        let gateway = FakeGateway()
        let log = Log()
        let host = WatchVoiceHost(gateway: gateway, profile: nil, overrides: .none, resuming: nil) { log.sent.append($0) }
        try await host.submit("hello", origin: .typed)
        #expect(log.sent == [host.key?.id].compactMap(\.self) && log.sent.count == 1)

        gateway.update { $0.submitResult = .failure(GatewayError.rpc(code: 4001, message: "invalid_params")) }
        await #expect(throws: (any Error).self) { try await host.submit("again", origin: .typed) }
        #expect(log.sent.count == 1, "the server refused it")
    }

    @Test func reportsGoInOrderAndAFailedOneIsTriedAgain() async {
        let log = Log()
        var failures = 1
        let reporter = WatchSentReporter(sleep: { _ in }, report: { id in
            if failures > 0 {
                failures -= 1
                throw URLError(.networkConnectionLost)
            }
            log.sent.append(id)
        })
        reporter.sent("s1")
        reporter.sent("s2")
        #expect(await eventually { log.sent == ["s1", "s2"] })
    }

    @Test func theHandoffCarriesThePhonesDeviceID() throws {
        let handoff = WatchHandoff(account: nil, newChatProfile: nil, deviceID: "D-1")
        #expect(WatchHandoff.decode(context: try handoff.context())?.deviceID == "D-1")
    }
}
