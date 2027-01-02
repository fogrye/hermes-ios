import Contacts
import Foundation
import Testing
@testable import Hermes

@Suite("ContactFile")
struct ContactFileTests {
    private func card(_ lines: String...) -> String {
        (["BEGIN:VCARD", "VERSION:3.0"] + lines + ["END:VCARD", ""]).joined(separator: "\r\n")
    }

    private func contacts(_ text: String) -> [CNContact] {
        ContactFile.contacts(in: Data(text.utf8))
    }

    @Test("a card is one contact with its name and number")
    func oneCard() throws {
        let found = contacts(card("N:Lovelace;Ada;;;", "FN:Ada Lovelace", "TEL;TYPE=CELL:+44 20 7946 0123"))
        try #require(found.count == 1)
        #expect(ContactFile.name(of: found[0]) == "Ada Lovelace")
        #expect(found[0].phoneNumbers.map(\.value.stringValue) == ["+44 20 7946 0123"])
    }

    @Test("a file of several cards keeps them all, in the file's order")
    func twoCards() {
        let found = contacts(
            card("N:Lovelace;Ada;;;", "FN:Ada Lovelace") + card("N:Hopper;Grace;;;", "FN:Grace Hopper")
        )
        #expect(found.map(ContactFile.name(of:)) == ["Ada Lovelace", "Grace Hopper"])
    }

    @Test("what is not a card has no contacts", arguments: ["", "not a contact card", "name,city\nAda,London\n"])
    func notACard(_ text: String) {
        #expect(contacts(text).isEmpty)
    }

    @Test("bytes that are not text have no contacts")
    func binary() {
        #expect(ContactFile.contacts(in: Data([0xFF, 0x00, 0x89, 0x50, 0x4E, 0x47])).isEmpty)
    }

    @Test("a card of a company alone is named by the company")
    func companyOnly() throws {
        let found = contacts(card("ORG:Analytical Engines"))
        try #require(found.count == 1)
        #expect(ContactFile.name(of: found[0]) == "Analytical Engines")
    }

    @Test("a card of an address alone is named by it")
    func emailOnly() throws {
        let found = contacts(card("EMAIL;TYPE=WORK:ada@example.com"))
        try #require(found.count == 1)
        #expect(ContactFile.name(of: found[0]) == "ada@example.com")
    }
}
