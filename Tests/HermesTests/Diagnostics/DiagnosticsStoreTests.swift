import Foundation
import Testing
@testable import Hermes

struct DiagnosticsStoreTests {
    private func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "diagnostics-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    /// A moment `days` days after 2026-12-01 00:00 UTC.
    private func day(_ days: Int) -> Date {
        Date(timeIntervalSince1970: 1_796_083_200 + Double(days) * 86_400)
    }

    private func payload(_ bytes: Int = 10) -> Data {
        Data(repeating: UInt8(ascii: "x"), count: bytes)
    }

    @Test func stampIsUTCAndSortsAsTheDateDoes() {
        #expect(DiagnosticsStore.stamp(Date(timeIntervalSince1970: 1_796_083_200)) == "20261201T000000Z")
        #expect(DiagnosticsStore.stamp(day(1)) > DiagnosticsStore.stamp(day(0)))
        #expect(DiagnosticsStore.stamp(Date(timeIntervalSince1970: 1_796_083_200 + 3_661)) == "20261201T010101Z")
    }

    @Test func reportsComeNewestPeriodFirstWhateverTheArrivalOrder() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DiagnosticsStore(directory: directory)
        try await store.save(payload(), kind: .metrics, periodEnd: day(2))
        try await store.save(payload(), kind: .diagnostics, periodEnd: day(5))
        try await store.save(payload(), kind: .metrics, periodEnd: day(1))

        let names = await store.reports().map(\.name)
        #expect(names.count == 3)
        #expect(names[0].hasPrefix(DiagnosticsStore.stamp(day(5))) && names[0].contains("-diagnostics-"))
        #expect(names[1].hasPrefix(DiagnosticsStore.stamp(day(2))) && names[1].contains("-metrics-"))
        #expect(names[2].hasPrefix(DiagnosticsStore.stamp(day(1))))
    }

    @Test func theJSONIsStoredAsReceived() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DiagnosticsStore(directory: directory)
        let json = Data(#"{"crashDiagnostics":[{"signal":11}]}"#.utf8)
        let url = try #require(try await store.save(json, kind: .diagnostics, periodEnd: day(0)))

        #expect(try Data(contentsOf: url) == json)
        #expect(await store.reports().first?.bytes == json.count)
    }

    @Test func tooManyFilesDropTheOldestPeriods() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DiagnosticsStore(directory: directory, maxFiles: 3)
        for index in 0 ..< 5 { try await store.save(payload(), kind: .metrics, periodEnd: day(index)) }

        let kept = await store.reports().map(\.name)
        #expect(kept.count == 3)
        #expect(kept.map { String($0.prefix(16)) } == [day(4), day(3), day(2)].map(DiagnosticsStore.stamp))
    }

    @Test func aReportOlderThanEveryStoredOneIsDroppedWhenThereIsNoRoom() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DiagnosticsStore(directory: directory, maxFiles: 2)
        try await store.save(payload(), kind: .metrics, periodEnd: day(3))
        try await store.save(payload(), kind: .metrics, periodEnd: day(4))

        let late = try await store.save(payload(), kind: .metrics, periodEnd: day(1))
        #expect(late == nil)
        #expect(await store.count() == 2)
        #expect(await store.reports().map { String($0.name.prefix(16)) } == [day(4), day(3)].map(DiagnosticsStore.stamp))
    }

    @Test func tooManyBytesDropTheOldestPeriods() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DiagnosticsStore(directory: directory, maxFiles: 30, maxBytes: 100)
        for index in 0 ..< 4 { try await store.save(payload(40), kind: .diagnostics, periodEnd: day(index)) }

        let kept = await store.reports()
        #expect(kept.count == 2, "two of 40 bytes fit in 100, three do not")
        #expect(kept.reduce(0) { $0 + $1.bytes } == 80)
        #expect(kept.map { String($0.name.prefix(16)) } == [day(3), day(2)].map(DiagnosticsStore.stamp))
    }

    @Test func aReportBiggerThanTheWholeBoundIsNotKept() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DiagnosticsStore(directory: directory, maxBytes: 100)
        try await store.save(payload(40), kind: .metrics, periodEnd: day(0))

        #expect(try await store.save(payload(500), kind: .diagnostics, periodEnd: day(9)) == nil)
        #expect(await store.count() == 1, "the older small report is not lost to it")
    }

    @Test func removeAllEmptiesTheStoreAndItKeepsWorking() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DiagnosticsStore(directory: directory)
        for index in 0 ..< 3 { try await store.save(payload(), kind: .metrics, periodEnd: day(index)) }
        #expect(await store.count() == 3)

        await store.removeAll()
        #expect(await store.count() == 0)
        try await store.save(payload(), kind: .diagnostics, periodEnd: day(7))
        #expect(await store.count() == 1)
    }

    @Test func aMissingDirectoryIsAnEmptyStore() async {
        let store = DiagnosticsStore(directory: makeDirectory())
        #expect(await store.reports().isEmpty)
        await store.removeAll()
        #expect(await store.count() == 0)
    }

    @Test func anEmptyPayloadIsNotWritten() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DiagnosticsStore(directory: directory)

        #expect(try await store.save(Data(), kind: .metrics, periodEnd: day(0)) == nil)
        #expect(await store.count() == 0)
    }

    @Test func emptyUnparsableAndForeignFilesDoNotBreakListingOrPruning() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        // A zero-byte report, one that is not JSON, a stray file of another kind and a folder that looks like a report.
        let empty = directory.appending(path: "\(DiagnosticsStore.stamp(day(0)))-metrics-00000000.json")
        let garbage = directory.appending(path: "\(DiagnosticsStore.stamp(day(1)))-diagnostics-11111111.json")
        try Data().write(to: empty)
        try Data([0xFF, 0x00, 0xFE, 0x7B]).write(to: garbage)
        try Data("notes".utf8).write(to: directory.appending(path: "notes.txt"))
        try files.createDirectory(at: directory.appending(path: "folder.json"), withIntermediateDirectories: true)

        let store = DiagnosticsStore(directory: directory, maxFiles: 2)
        #expect(await store.reports().map(\.name) == [garbage.lastPathComponent, empty.lastPathComponent])
        #expect(await store.reports().map(\.bytes) == [4, 0])

        try await store.save(payload(), kind: .metrics, periodEnd: day(2))
        let kept = await store.reports().map(\.name)
        #expect(kept.count == 2)
        #expect(kept.last == garbage.lastPathComponent, "the oldest, the empty file, went first")
        #expect(!files.fileExists(atPath: empty.path))
        #expect(files.fileExists(atPath: directory.appending(path: "notes.txt").path), "what is not a report is left alone")

        await store.removeAll()
        #expect(await store.count() == 0)
        #expect(files.fileExists(atPath: directory.appending(path: "notes.txt").path))
    }

    @Test func theArchiveIsAZipOfTheReports() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DiagnosticsStore(directory: directory)
        try await store.save(Data(#"{"a":1}"#.utf8), kind: .metrics, periodEnd: day(0))

        let archive = try await store.makeArchive(now: day(1))
        #expect(archive.lastPathComponent == "Hermes-Diagnostics-\(DiagnosticsStore.stamp(day(1))).zip")
        let head = try Data(contentsOf: archive).prefix(2)
        #expect(Array(head) == [0x50, 0x4B], "a zip starts with PK")
    }
}
