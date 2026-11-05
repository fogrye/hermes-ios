import Foundation
import Testing
@testable import HermesCore

@Suite("TokenSet.needsRefresh")
struct TokenSetTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func tokens(expiresIn: TimeInterval?, refresh: String? = "r") -> TokenSet {
        TokenSet(accessToken: "a", refreshToken: refresh, expiresAt: expiresIn.map { now.addingTimeInterval($0) },
                 provider: "basic", userID: "u")
    }

    @Test func boundaryAtDefaultMargin() {
        #expect(tokens(expiresIn: 61).needsRefresh(now: now) == false)
        #expect(tokens(expiresIn: 60).needsRefresh(now: now) == true)  // exactly at the margin refreshes
        #expect(tokens(expiresIn: 59).needsRefresh(now: now) == true)
        #expect(tokens(expiresIn: 0).needsRefresh(now: now) == true)
        #expect(tokens(expiresIn: -3600).needsRefresh(now: now) == true)
    }

    @Test func customMargin() {
        #expect(tokens(expiresIn: 200).needsRefresh(now: now, margin: 300))
        #expect(!tokens(expiresIn: 200).needsRefresh(now: now, margin: 100))
    }

    @Test func nothingToRefreshWithoutRefreshTokenOrExpiry() {
        #expect(!tokens(expiresIn: -10, refresh: nil).needsRefresh(now: now))
        #expect(!tokens(expiresIn: nil).needsRefresh(now: now))
    }

    @Test func accountRoundTripsThroughCodable() throws {
        let server = try ServerAddress.parse("https://host")
        let credentials: [Credential] = [.none, .sessionToken("tok"), .bearer(tokens(expiresIn: 100))]
        for credential in credentials {
            let account = Account(server: server, credential: credential, displayName: "Tester")
            let decoded = try JSONDecoder().decode(Account.self, from: JSONEncoder().encode(account))
            #expect(decoded == account)
        }
    }
}

@Suite("JSONValue")
struct JSONValueTests {
    private let sample = #"{"s":"x","n":-1.5,"i":3,"b":true,"z":null,"a":[1,"two",{"k":[]}],"o":{"deep":{"v":false}}}"#

    @Test func decodesEveryKind() throws {
        let value = try #require(JSONValue.parse(sample))
        #expect(value["s"]?.stringValue == "x")
        #expect(value["n"]?.doubleValue == -1.5)
        #expect(value["n"]?.intValue == nil)  // fractional numbers are not Ints
        #expect(value["i"]?.intValue == 3)
        #expect(value["b"]?.boolValue == true)
        #expect(value["z"]?.isNull == true)
        #expect(value["a"]?.arrayValue?.count == 3)
        #expect(value["o"]?["deep"]?["v"]?.boolValue == false)
        #expect(value["missing"] == nil)
        #expect(JSONValue.string("x")["k"] == nil)
    }

    @Test func roundTripsThroughCodable() throws {
        let value = try #require(JSONValue.parse(sample))
        let again = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
        #expect(again == value)
    }

    @Test func integersEncodeWithoutFraction() throws {
        // The server validates fences as integers; `3.0` would be rejected.
        let data = try JSONEncoder().encode(JSONValue.object(["rev": .number(3)]))
        #expect(String(decoding: data, as: UTF8.self) == #"{"rev":3}"#)
    }

    @Test func parseRejectsNonJSON() {
        #expect(JSONValue.parse("not json") == nil)
        #expect(JSONValue.parse("") == nil)
    }

    @Test func intValueIsExactAndNeverTraps() {
        #expect(JSONValue.number(1e20).intValue == nil)
        #expect(JSONValue.number(-1e20).intValue == nil)
        #expect(JSONValue.number(2.5).intValue == nil)
        #expect(JSONValue.number(3.0).intValue == 3)
        #expect(JSONValue.number(-7).intValue == -7)
        #expect(JSONValue.number(.infinity).intValue == nil)
        #expect(JSONValue.number(.nan).intValue == nil)
    }

    @Test func prettyPrintedIsSortedAndStringsAreUnquoted() {
        #expect(JSONValue.string("plain").prettyPrinted() == "plain")
        let text = JSONValue.object(["b": .number(1), "a": .string("x/y")]).prettyPrinted()
        #expect(text == "{\n  \"a\" : \"x/y\",\n  \"b\" : 1\n}")
    }
}
