import Foundation
import Testing
@testable import Hermes

@Suite("LinkOpening")
struct LinkOpeningTests {
    @Test("web addresses open in the app when the setting says so")
    func routing() throws {
        let web = try #require(URL(string: "https://example.com/a"))
        #expect(LinkOpening.shouldOpenInApp(web, opensInApp: true))
        #expect(!LinkOpening.shouldOpenInApp(web, opensInApp: false))
    }

    @Test("mail and other schemes always go to the system")
    func schemes() throws {
        for text in ["mailto:a@b.c", "tel:123", "sms:1", "hermes://chat", "javascript:alert(1)", "https:///nohost"] {
            let url = try #require(URL(string: text))
            #expect(!LinkOpening.shouldOpenInApp(url, opensInApp: true), "\(text)")
        }
        #expect(LinkOpening.canOpenInApp(try #require(URL(string: "http://127.0.0.1:9521/x"))))
    }

    @Test("the default is the in-app browser")
    func defaultSetting() throws {
        let defaults = try #require(UserDefaults(suiteName: "LinkOpeningTests.\(UUID().uuidString)"))
        #expect(LinkOpening.opensInApp(defaults: defaults))
        defaults.set(false, forKey: LinkOpening.storageKey)
        #expect(!LinkOpening.opensInApp(defaults: defaults))
    }
}
