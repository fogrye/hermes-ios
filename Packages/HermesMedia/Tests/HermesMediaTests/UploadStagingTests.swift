import Foundation
import Testing
import UniformTypeIdentifiers

@testable import HermesMedia

@Suite("Upload staging")
struct UploadStagingTests {
    private func scratch(_ name: String, contents: String = "hello") throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("upload-staging-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return url
    }

    @Test("a picked file is copied under its own name and the original is left alone")
    func copiesTheFile() throws {
        let source = try scratch("Quarterly report.pdf", contents: "12345")
        defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
        let staged = try UploadStaging.stage(fileURL: source)
        defer { staged.remove() }
        #expect(staged.filename == "Quarterly report.pdf")
        #expect(staged.size == 5)
        #expect(staged.url != source)
        #expect(try Data(contentsOf: staged.url) == Data("12345".utf8))
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test("removing a staged upload deletes its directory")
    func removal() throws {
        let source = try scratch("a.txt")
        defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
        let staged = try UploadStaging.stage(fileURL: source)
        staged.remove()
        #expect(!FileManager.default.fileExists(atPath: staged.url.deletingLastPathComponent().path))
    }

    @Test("a folder is refused")
    func folders() throws {
        let source = try scratch("a.txt")
        defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
        #expect(throws: UploadStagingError.isFolder) { try UploadStaging.stage(fileURL: source.deletingLastPathComponent()) }
    }

    @Test("a missing file is unreadable")
    func missing() {
        #expect(throws: UploadStagingError.unreadable) {
            try UploadStaging.stage(fileURL: URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString).txt"))
        }
    }

    @Test("a photo or video without a usable name is named after its time, with the type's extension")
    func fallbackNames() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let stamp = UploadStaging.nameStamp(date)
        #expect(stamp.range(of: #"^\d{4}-\d{2}-\d{2} at \d{2}\.\d{2}\.\d{2}$"#, options: .regularExpression) != nil)
        #expect(UploadStaging.fallbackName(for: .jpeg, date: date) == "Photo \(stamp).jpeg")
        #expect(UploadStaging.fallbackName(for: .quickTimeMovie, date: date) == "Video \(stamp).mov")
        #expect(UploadStaging.fallbackName(for: nil, date: date) == "Photo \(stamp).bin")
        #expect(!stamp.contains(":") && !stamp.contains("/"))
    }
}
