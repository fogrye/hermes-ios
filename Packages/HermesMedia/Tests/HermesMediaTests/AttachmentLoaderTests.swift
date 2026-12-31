import Foundation
import HermesCore
import Testing
import UniformTypeIdentifiers
@testable import HermesMedia

@Suite("Attachment loader (files)")
struct AttachmentLoaderTests {
    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hermes-media-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func write(_ data: Data, named name: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    @Test func textFileKeepsBytesAndGetsMIMEFromExtension() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try write(Data("hello".utf8), named: "notes.txt", in: directory)
        let attachment = try AttachmentLoader.load(fileURL: url)
        #expect(attachment.kind == .file)
        #expect(attachment.mimeType == "text/plain")
        #expect(attachment.filename == "notes.txt")
        #expect(attachment.data == Data("hello".utf8))
        #expect(attachment.thumbnail == nil)
    }

    @Test func unknownExtensionDefaultsToOctetStream() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try write(Data([1, 2, 3]), named: "blob.zzqq9", in: directory)
        let attachment = try AttachmentLoader.load(fileURL: url)
        #expect(attachment.kind == .file)
        #expect(attachment.mimeType == "application/octet-stream")
    }

    @Test func pdfGetsPDFMIME() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try write(Data("%PDF-1.4".utf8), named: "paper.pdf", in: directory)
        #expect(try AttachmentLoader.load(fileURL: url).mimeType == "application/pdf")
    }

    @Test func imageFileGoesThroughTheImagePipeline() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let png = try #require(TestImages.encode(TestImages.twoTone(width: 3000, height: 1000), as: .png))
        let url = try write(png, named: "wide.png", in: directory)
        let attachment = try AttachmentLoader.load(fileURL: url)
        #expect(attachment.kind == .image)
        #expect(attachment.mimeType == "image/jpeg")
        #expect(attachment.filename == "wide.jpg")
        #expect(attachment.thumbnail != nil)
        let info = try #require(TestImages.inspect(attachment.data))
        #expect(info.width == 2048)
        #expect(info.height == 683)
    }

    @Test func corruptImageFileFallsBackToPlainFile() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try write(Data("not really a png".utf8), named: "broken.png", in: directory)
        let attachment = try AttachmentLoader.load(fileURL: url)
        #expect(attachment.kind == .file)
        #expect(attachment.mimeType == "image/png")
    }

    @Test func sharedFileKeepsTheNameTheUserKnowsItBy() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try write(Data("%PDF-1.4".utf8), named: "paper.pdf", in: directory)
        let attachment = try AttachmentLoader.load(sharedFileAt: url, filename: "Quarterly report.pdf")
        #expect(attachment.filename == "Quarterly report.pdf")
        #expect(attachment.mimeType == "application/pdf")
    }

    @Test func aSharedImageIsNotRejectedByItsSizeButAFileIs() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let png = try #require(TestImages.encode(TestImages.twoTone(width: 600, height: 400), as: .png))
        let image = try write(png, named: "shot.png", in: directory)
        #expect(try AttachmentLoader.load(sharedFileAt: image, filename: "Screenshot.png").kind == .image)

        let huge = directory.appendingPathComponent("huge.bin")
        FileManager.default.createFile(atPath: huge.path, contents: nil)
        let handle = try FileHandle(forWritingTo: huge)
        try handle.truncate(atOffset: UInt64(AttachmentLoader.maxFileSize + 1))
        try handle.close()
        #expect(throws: AttachmentError.tooLarge(limit: AttachmentLoader.maxFileSize)) {
            try AttachmentLoader.load(sharedFileAt: huge, filename: "huge.bin")
        }
    }

    @Test func oversizedFileIsRejectedFromMetadataWithoutReadingIt() throws {
        let directory = try makeDirectory()
        let url = directory.appendingPathComponent("huge.bin")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
            try? FileManager.default.removeItem(at: directory)
        }
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(AttachmentLoader.maxFileSize + 1)) // sparse
        try handle.close()
        // Unreadable on purpose: if the loader tried to read first it would throw `.unreadable`, not `.tooLarge`.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        #expect(throws: AttachmentError.tooLarge(limit: 25 * 1_048_576)) { try AttachmentLoader.load(fileURL: url) }
    }

    @Test func fileExactlyAtLimitIsAccepted() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("edge.bin")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(AttachmentLoader.maxFileSize))
        try handle.close()
        #expect(try AttachmentLoader.load(fileURL: url).data.count == AttachmentLoader.maxFileSize)
    }

    @Test func missingFileSaysWhy() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString).txt")
        let failure = try #require(throws: AttachmentLoadFailure.self) { try AttachmentLoader.load(fileURL: url) }
        #expect(failure.attempts.map(\.path) == ["read"] && failure.attempts.first?.domain == NSCocoaErrorDomain)
        #expect(failure.errorDescription?.hasPrefix("That file couldn't be read: ") == true)
    }

    @Test func directoryIsUnsupported() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(throws: AttachmentError.unsupported) { try AttachmentLoader.load(fileURL: directory) }
    }

    @Test func errorsHaveReadableDescriptions() {
        #expect(AttachmentError.tooLarge(limit: 25 * 1_048_576).errorDescription == "That file is larger than 25 MB.")
    }
}
