import CoreTransferable
import Foundation
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import HermesMedia

/// What the photo library hands over, scripted: the simulator's library has no iCloud and no network to fail.
private struct FakeSource: PickedSource {
    var supportedContentTypes: [UTType] = [.jpeg, .heic]
    var file: @Sendable () async throws -> URL? = { nil }
    var data: @Sendable () async throws -> Data? = { nil }

    func pickedFile() async throws -> URL? { try await file() }
    func pickedData() async throws -> Data? { try await data() }
}

private func jpeg() throws -> Data { try #require(TestImages.encode(TestImages.twoTone(width: 40, height: 30), as: .jpeg)) }

struct PickedItemTests {
    /// A Live Photo is offered both as its bundle (a folder) and as the picture. Asking for "any item" got the folder,
    /// and the app said "That file couldn't be read."
    @Test func aLivePhotoArrivesAsItsPicture() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString)")
        let bundle = folder.appendingPathComponent("IMG_1.pvt", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let still = folder.appendingPathComponent("IMG_1.jpg")
        try jpeg().write(to: still)
        defer { try? FileManager.default.removeItem(at: folder) }

        let provider = NSItemProvider()
        for (type, url) in [("com.apple.live-photo-bundle", bundle), (UTType.jpeg.identifier, still)] {
            provider.registerFileRepresentation(forTypeIdentifier: type, fileOptions: [], visibility: .all) { done in
                done(url, false, nil)
                return nil
            }
        }
        let picked: URL = try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadTransferable(type: PickedImageFile.self) { continuation.resume(with: $0.map(\.url)) }
        }
        defer { try? FileManager.default.removeItem(at: picked.deletingLastPathComponent()) }
        #expect((try picked.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == false)
        #expect(picked.pathExtension.lowercased() == "jpg" || picked.pathExtension.lowercased() == "jpeg")
    }

    @Test func aFileThatCannotBeReadFallsBackToTheBytes() async throws {
        let bytes = try jpeg()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hermes-picked-\(UUID().uuidString)")
        let bundle = folder.appendingPathComponent("IMG_1.pvt", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let attachment = try await AttachmentLoader.load(picked: FakeSource(file: { bundle }, data: { bytes }))
        #expect(attachment.kind == .image)
    }

    @Test func aPassingFailureIsTriedAgain() async throws {
        let bytes = try jpeg()
        let calls = Mutex(0)
        let attachment = try await AttachmentLoader.load(picked: FakeSource(data: {
            if calls.withLock({ $0 += 1; return $0 }) == 1 { throw URLError(.networkConnectionLost) }
            return bytes
        }))
        #expect(attachment.kind == .image)
    }

    @Test func anICloudPhotoThatCannotBeDownloadedSaysSoAndKeepsEveryAnswer() async throws {
        let network = NSError(domain: "PHPhotosErrorDomain", code: 3169, userInfo: [
            NSLocalizedDescriptionKey: "A network connection is required.",
            NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: -1009),
        ])
        let source = FakeSource(file: { throw network }, data: { throw network })
        let failure = try await #require(throws: AttachmentLoadFailure.self) { try await AttachmentLoader.load(picked: source) }
        #expect(failure.errorDescription
            == "This photo is in iCloud and could not be downloaded: A network connection is required. (PHPhotosErrorDomain 3169)")
        #expect(failure.types == ["public.jpeg", "public.heic"])
        #expect(failure.attempts.map(\.path) == ["file", "data", "file", "data"])
        #expect(failure.attempts.first?.underlying == "NSURLErrorDomain -1009")
    }

    @Test func bytesThatAreNoPictureAreNamedAsSuch() async throws {
        let source = FakeSource(data: { Data("not a picture".utf8) })
        let failure = try await #require(throws: AttachmentLoadFailure.self) { try await AttachmentLoader.load(picked: source) }
        #expect(failure.attempts.map(\.path).contains("data+decode"))
        #expect(failure.errorDescription?.hasPrefix("That photo couldn't be read: It is no picture") == true)
    }

    @Test func stagingAPhotoForTheFilesTabKeepsTheReason() async throws {
        let denied = NSError(domain: "PHPhotosErrorDomain", code: 3311, userInfo: [NSLocalizedDescriptionKey: "Access was denied."])
        let source = FakeSource(file: { throw denied }, data: { throw denied })
        let failure = try await #require(throws: AttachmentLoadFailure.self) { try await UploadStaging.stage(picked: source) }
        #expect(failure.errorDescription == "That photo couldn't be read: Access was denied. (PHPhotosErrorDomain 3311)")
    }
}
