import Foundation
import Testing
@testable import HermesCore

@Suite("ServerAddress")
struct ServerAddressTests {
    @Test(arguments: [
        ("hermes.example.com", "https://hermes.example.com"),
        ("  Hermes.Example.com  ", "https://hermes.example.com"),
        ("192.168.1.5:9119", "http://192.168.1.5:9119"),
        ("10.0.0.2", "http://10.0.0.2"),
        ("172.16.5.5:80", "http://172.16.5.5:80"),
        ("100.64.0.1:9119", "http://100.64.0.1:9119"),
        ("100.127.255.254", "http://100.127.255.254"),
        ("localhost:9119", "http://localhost:9119"),
        ("127.0.0.1:9119", "http://127.0.0.1:9119"),
        ("mac-mini", "http://mac-mini"),
        ("studio.local:9119", "http://studio.local:9119"),
        ("box.tail1234.ts.net", "http://box.tail1234.ts.net"),
        ("100.128.0.1", "https://100.128.0.1"),
        ("172.32.0.1", "https://172.32.0.1"),
        ("8.8.8.8:9119", "https://8.8.8.8:9119"),
        ("https://host/prefix/", "https://host/prefix"),
        ("https://host/a/b///", "https://host/a/b"),
        ("https://host:8443/", "https://host:8443"),
        ("http://192.168.0.9:9119/hermes/", "http://192.168.0.9:9119/hermes"),
        ("https://user:pw@host.example/p?x=1#frag", "https://host.example/p"),
        ("10.0.0.1.evil.com", "https://10.0.0.1.evil.com"),
    ])
    func parsesAndNormalizes(input: String, expected: String) throws {
        #expect(try ServerAddress.parse(input).description == expected)
    }

    @Test func publicPlainHTTPIsRefused() {
        #expect(throws: ServerAddressError.insecureRemote(host: "example.com")) {
            try ServerAddress.parse("http://example.com")
        }
        #expect(throws: ServerAddressError.insecureRemote(host: "100.128.1.1")) {
            try ServerAddress.parse("http://100.128.1.1:9119")
        }
    }

    @Test func emptyAndInvalidInput() {
        #expect(throws: ServerAddressError.empty) { try ServerAddress.parse("   ") }
        #expect(throws: ServerAddressError.invalid) { try ServerAddress.parse("ftp://host") }
        #expect(throws: ServerAddressError.invalid) { try ServerAddress.parse("https://") }
    }

    @Test(arguments: [
        ("localhost", true), ("::1", true), ("[::1]", true), ("fe80::1", true), ("fd12::1", true),
        ("169.254.1.1", true), ("192.168.255.255", true), ("172.15.0.1", false), ("172.32.0.1", false),
        ("192.169.0.1", false), ("example.com", false), ("2001:db8::1", false), ("999.1.1.1", false),
        ("10.0.0.1.evil.com", false), ("192.168.1.1.example.org", false), ("10.0.0", false), ("10.0.0.1.", false),
    ])
    func plainHTTPAllowList(host: String, allowed: Bool) {
        #expect(ServerAddress.allowsPlainHTTP(host: host) == allowed)
    }

    @Test func urlKeepsPathPrefix() throws {
        let server = try ServerAddress.parse("https://host/prefix/")
        #expect(server.url("/api/status").absoluteString == "https://host/prefix/api/status")
        let root = try ServerAddress.parse("https://host")
        #expect(root.url("/").absoluteString == "https://host/")
    }

    @Test func queryValuesAreEncodedForFormDecoders() throws {
        let server = try ServerAddress.parse("https://host")
        let url = server.url("/api/sessions/search", query: [
            URLQueryItem(name: "q", value: "a+b & c=d"),
            URLQueryItem(name: "path", value: "/Users/x/My File.png"),
            URLQueryItem(name: "skip", value: nil),
        ])
        #expect(url.absoluteString == "https://host/api/sessions/search?q=a%2Bb%20%26%20c%3Dd&path=/Users/x/My%20File.png")
        let decoded = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(decoded?.first { $0.name == "q" }?.value == "a+b & c=d")
        #expect(decoded?.count == 2)
    }

    @Test func webSocketURLDerivation() throws {
        let secure = try ServerAddress.parse("https://host/prefix")
        #expect(secure.webSocketURL("/api/ws").absoluteString == "wss://host/prefix/api/ws")
        let plain = try ServerAddress.parse("192.168.1.5:9119")
        let url = plain.webSocketURL("/api/ws", query: [URLQueryItem(name: "ticket", value: "a+b/c")])
        #expect(url.absoluteString == "ws://192.168.1.5:9119/api/ws?ticket=a%2Bb/c")
    }

    @Test func codableRoundTrip() throws {
        let server = try ServerAddress.parse("https://host/p")
        let decoded = try JSONDecoder().decode(ServerAddress.self, from: JSONEncoder().encode(server))
        #expect(decoded == server)
    }
}
