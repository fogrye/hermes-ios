import Foundation
import HermesCore
import Testing
@testable import Hermes

/// `server-plugin/hermes-live-activity/tests/fixtures/content-state.json` is shared with the plugin's own tests
/// (`tests/test_content.py` builds every `state` from a turn and compares). Here the app's `ContentState` reads each one the
/// way ActivityKit reads a push's `content-state`: if either side changes a key or a phase, one of the two suites fails.
private final class BundleAnchor {}

private struct ContentStateFixture: Decodable {
    struct Case: Decodable {
        var name: String
        var state: JSONValue
    }

    var cases: [Case]

    static func load() throws -> Self {
        let url = try #require(Bundle(for: BundleAnchor.self).url(forResource: "content-state", withExtension: "json"))
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }
}

@Suite("Live Activity push payload")
struct LiveActivityPushFixtureTests {
    private func data(_ value: JSONValue) throws -> Data { try JSONEncoder().encode(value) }

    @Test func everyServerStateDecodesAndReEncodesToTheSameJSON() throws {
        let fixture = try ContentStateFixture.load()
        #expect(fixture.cases.count >= 10)
        for fixtureCase in fixture.cases {
            let state = try JSONDecoder().decode(TurnActivityAttributes.ContentState.self, from: data(fixtureCase.state))
            let again = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(state))
            #expect(again == fixtureCase.state, "\(fixtureCase.name): the app writes back exactly what the server sent")
        }
    }

    @Test func theDecodedFieldsAreWhatTheServerMeant() throws {
        let cases = Dictionary(uniqueKeysWithValues: try ContentStateFixture.load().cases.map { ($0.name, $0.state) })
        func state(_ name: String) throws -> TurnActivityAttributes.ContentState {
            try JSONDecoder().decode(TurnActivityAttributes.ContentState.self, from: data(try #require(cases[name])))
        }

        let minimal = try state("minimal identity")
        #expect(minimal.phase == .thinking && minimal.chatTitle == "hello there" && minimal.agentName == "Hermes")
        #expect(minimal.profile == nil && minimal.avatarFile == nil && minimal.request == nil)

        let tool = try state("tool: terminal")
        #expect(tool.phase == .tool && tool.step == "Running echo hi" && tool.symbol == "terminal" && tool.avatarFile == "atlas.png")
        #expect(try state("tool: hidden").step == "Working")

        let approval = try state("approval")
        #expect(approval.phase == .approval && approval.phase.needsInput && approval.step == "Needs your approval")
        let request = try #require(approval.request)
        #expect(request.id == "call_0" && request.text == "rm -rf /tmp/x" && request.reason == "delete in root path")
        #expect(request.storedSessionID == "20261120_101010_abcdef" && request.profile == "atlas")
        #expect(!request.canAnswerHere, "the server cannot vouch for the Lock Screen policy: the buttons stay in the app")

        let question = try state("question")
        #expect(question.phase == .clarify && question.request?.reason == nil)

        let done = try state("done")
        #expect(done.phase == .done && done.phase.isFinished && done.duration == 12.5 && done.excerpt == "All done.")
        #expect(try state("failed").phase == .failed && state("stopped").phase == .stopped)
    }

    /// Strings the server cuts are cut the same way the app cuts them, so a state it sends is already `fitted()`.
    @Test func aServerStateIsAlreadyFitted() throws {
        for fixtureCase in try ContentStateFixture.load().cases {
            let state = try JSONDecoder().decode(TurnActivityAttributes.ContentState.self, from: data(fixtureCase.state))
            #expect(state.fitted() == state, Comment(rawValue: fixtureCase.name))
        }
    }

    @Test func theServersCutMatchesTheAppsCut() {
        let long = String(repeating: "x", count: 100)
        #expect(TurnActivityAttributes.ContentState.cut(long, 10) == String(repeating: "x", count: 9) + "…")
        #expect(TurnActivityAttributes.ContentState.cut("a\nb\n\nc", 10) == "a b c")
    }

    @Test func pushToStartAttributesAreReadInEveryEncodingAnActivityKitDecoderMayUse() throws {
        let unix = 1_800_000_000.0
        let expected = Date(timeIntervalSince1970: unix)
        // What the plugin sends: seconds since 2001-01-01 (the default coding of `Date`).
        let reference = Data(#"{"startedAt":\#(unix - 978_307_200)}"#.utf8)
        #expect(try JSONDecoder().decode(TurnActivityAttributes.self, from: reference).startedAt == expected)
        // Unix seconds, and ISO 8601 text under a decoder that reads dates that way.
        #expect(try JSONDecoder().decode(TurnActivityAttributes.self, from: Data(#"{"startedAt":\#(unix)}"#.utf8)).startedAt == expected)
        let iso = JSONDecoder()
        iso.dateDecodingStrategy = .iso8601
        #expect(try iso.decode(TurnActivityAttributes.self, from: Data(#"{"startedAt":"2027-01-15T08:00:00Z"}"#.utf8)).startedAt
            == Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test func theAttributesKeepTheirOwnEncoding() throws {
        let attributes = TurnActivityAttributes(startedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let round = try JSONDecoder().decode(TurnActivityAttributes.self, from: JSONEncoder().encode(attributes))
        #expect(round == attributes)
        let json = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(attributes))
        #expect(json == .object(["startedAt": .number(1_800_000_000 - 978_307_200)]))
    }
}

@Suite("Live Activity push environment")
struct LiveActivityPushEnvironmentTests {
    /// A provisioning profile is a signed envelope around an XML plist: bytes before and after the list are not XML.
    private func profile(apsEnvironment: String?) -> Data {
        let entitlement = apsEnvironment.map { "<key>aps-environment</key><string>\($0)</string>" } ?? ""
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>Name</key><string>iOS Team Provisioning Profile</string><key>Entitlements</key><dict>\(entitlement)<key>application-identifier</key><string>X.xyz.kuvshynov.hermes</string></dict></dict></plist>
        """
        return Data([0x30, 0x82, 0x0A, 0x3B, 0x06, 0x09]) + Data(plist.utf8) + Data([0x00, 0x01, 0xFF, 0x02])
    }

    @Test func aDevelopmentProfileMeansTheSandbox() {
        #expect(LiveActivityPushEnvironment.detect(provisioningProfile: profile(apsEnvironment: "development")) == .sandbox)
    }

    @Test func aDistributionProfileMeansProduction() {
        #expect(LiveActivityPushEnvironment.detect(provisioningProfile: profile(apsEnvironment: "production")) == .production)
    }

    @Test func noProfileIsAStoreBuildAndNoEntitlementIsProduction() {
        #expect(LiveActivityPushEnvironment.detect(provisioningProfile: nil) == .production)
        #expect(LiveActivityPushEnvironment.detect(provisioningProfile: profile(apsEnvironment: nil)) == .production)
        #expect(LiveActivityPushEnvironment.detect(provisioningProfile: Data("garbage".utf8)) == .production)
    }

    @Test func theDeviceIDIsCreatedOnceAndKept() {
        let defaults = TestDefaults.make()
        let first = LiveActivityPushEnvironment.deviceID(defaults: defaults)
        #expect(!first.isEmpty && LiveActivityPushEnvironment.deviceID(defaults: defaults) == first)
    }
}
