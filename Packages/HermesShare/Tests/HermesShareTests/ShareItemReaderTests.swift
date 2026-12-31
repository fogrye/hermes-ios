import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import HermesShare

@Suite("Share item reader")
struct ShareItemReaderTests {
    private func reader(_ test: TestContainer) throws -> ShareItemReader {
        let directory = try ShareImportStore(container: test.container).beginStaging(id: UUID().uuidString)
        return ShareItemReader(stagingDirectory: directory)
    }

    private func entry(_ provider: NSItemProvider, title: String? = nil) -> ShareItemReader.Entry {
        .init(provider: provider, title: title)
    }

    private func write(_ name: String, _ data: Data, in test: TestContainer) throws -> URL {
        try FileManager.default.createDirectory(at: test.root, withIntermediateDirectories: true)
        let url = test.root.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    /// A provider for a file, named the way hosts name theirs.
    private func fileProvider(_ url: URL) throws -> NSItemProvider {
        let provider = try #require(NSItemProvider(contentsOf: url))
        provider.suggestedName = url.deletingPathExtension().lastPathComponent
        return provider
    }

    private func png(width: Int = 64, height: Int = 48) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// Photos offers a Live Photo as its bundle (a folder) and as the picture: the picture is taken.
    @Test func aLivePhotoIsSharedAsItsPicture() async throws {
        let test = TestContainer()
        defer { test.remove() }
        let still = try write("IMG_1.png", png(), in: test)
        let bundle = test.root.appendingPathComponent("IMG_1.pvt", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let provider = NSItemProvider()
        for (type, url) in [("com.apple.live-photo-bundle", bundle), (UTType.png.identifier, still)] {
            provider.registerFileRepresentation(forTypeIdentifier: type, fileOptions: [], visibility: .all) { done in
                done(url, false, nil)
                return nil
            }
        }
        let content = await (try reader(test)).read([entry(provider)])
        #expect(content.attachments.map(\.typeIdentifier) == [UTType.png.identifier] && content.attachments.first?.isImage == true)
        #expect(content.skipped.isEmpty)
    }

    @Test func aWebAddressBecomesALinkWithTheHostsTitle() async throws {
        let test = TestContainer()
        defer { test.remove() }
        let url = URL(string: "https://example.com/page")!
        let provider = NSItemProvider(item: url as NSURL, typeIdentifier: UTType.url.identifier)
        let content = await (try reader(test)).read([entry(provider, title: "The page")])
        #expect(content.links == [SharedLink(url: url, title: "The page")])
        #expect(content.attachments.isEmpty)
    }

    @Test func plainTextStaysText() async throws {
        let test = TestContainer()
        defer { test.remove() }
        let provider = NSItemProvider(item: "Some note" as NSString, typeIdentifier: UTType.plainText.identifier)
        let content = await (try reader(test)).read([entry(provider)])
        #expect(content.texts == ["Some note"])
    }

    @Test func veryLongTextIsAttachedAsAFile() async throws {
        let test = TestContainer()
        defer { test.remove() }
        let long = String(repeating: "word ", count: ShareLimits.maxInlineTextLength)
        let provider = NSItemProvider(item: long as NSString, typeIdentifier: UTType.plainText.identifier)
        let reader = try reader(test)
        let content = await reader.read([entry(provider)])
        #expect(content.texts.isEmpty)
        let attachment = try #require(content.attachments.first)
        #expect(attachment.filename == "Shared text.txt")
        let stored = try String(contentsOf: reader.stagingDirectory.appendingPathComponent(attachment.storedName), encoding: .utf8)
        #expect(stored == long)
    }

    @Test func anImageIsCopiedWithItsNameAndGetsAThumbnail() async throws {
        let test = TestContainer()
        defer { test.remove() }
        let url = try write("IMG_0042.png", try png(), in: test)
        let provider = try fileProvider(url)
        let reader = try reader(test)
        let content = await reader.read([entry(provider)])
        let attachment = try #require(content.attachments.first)
        #expect(attachment.isImage)
        #expect(attachment.filename == "IMG_0042.png")
        #expect(FileManager.default.fileExists(atPath: reader.stagingDirectory.appendingPathComponent(attachment.storedName).path))
        #expect(content.thumbnails[attachment.storedName] != nil)
    }

    @Test func aPDFIsAFileNotText() async throws {
        let test = TestContainer()
        defer { test.remove() }
        let url = try write("Report.pdf", Data("%PDF-1.4 test".utf8), in: test)
        let provider = try fileProvider(url)
        let content = await (try reader(test)).read([entry(provider)])
        let attachment = try #require(content.attachments.first)
        #expect(attachment.filename == "Report.pdf")
        #expect(!attachment.isImage)
        #expect(attachment.typeIdentifier == UTType.pdf.identifier)
        #expect(content.texts.isEmpty)
    }

    @Test func aTextFileFromFilesIsAFileNotInlineText() async throws {
        let test = TestContainer()
        defer { test.remove() }
        let url = try write("notes.md", Data("# Notes".utf8), in: test)
        let provider = try fileProvider(url)
        let content = await (try reader(test)).read([entry(provider)])
        #expect(content.attachments.map(\.filename) == ["notes.md"])
        #expect(content.texts.isEmpty)
    }

    @Test func tooManyFilesAreCountedNotTaken() async throws {
        let test = TestContainer()
        defer { test.remove() }
        var providers: [ShareItemReader.Entry] = []
        for index in 0..<(ShareLimits.maxAttachments + 2) {
            providers.append(entry(try fileProvider(try write("f\(index).pdf", Data("x".utf8), in: test))))
        }
        let content = await (try reader(test)).read(providers)
        #expect(content.attachments.count == ShareLimits.maxAttachments)
        #expect(content.skipped.map(\.reason) == [.overLimit, .overLimit])
    }

    @Test func theAddressRepeatedAsTextIsDropped() async throws {
        let test = TestContainer()
        defer { test.remove() }
        let url = URL(string: "https://example.com")!
        let entries = [
            entry(NSItemProvider(item: url as NSURL, typeIdentifier: UTType.url.identifier)),
            entry(NSItemProvider(item: "https://example.com" as NSString, typeIdentifier: UTType.plainText.identifier)),
        ]
        let content = await (try reader(test)).read(entries)
        #expect(content.links.count == 1)
        #expect(content.texts.isEmpty)
    }

    @Test func aPageDescriptionFromSafariFillsTheLink() async throws {
        let test = TestContainer()
        defer { test.remove() }
        let url = URL(string: "https://example.com/a")!
        let results: NSDictionary = [
            ShareItemReader.preprocessingResultsKey: ["url": url.absoluteString, "title": "A page", "selection": "Chosen words"],
        ]
        let entries = [
            entry(NSItemProvider(item: url as NSURL, typeIdentifier: UTType.url.identifier)),
            entry(NSItemProvider(item: results, typeIdentifier: "com.apple.property-list")),
        ]
        let content = await (try reader(test)).read(entries)
        #expect(content.links == [SharedLink(url: url, title: "A page", selection: "Chosen words")])
    }

    @Test func aPageWithoutAURLProviderStillBecomesALink() async throws {
        let test = TestContainer()
        defer { test.remove() }
        let results: NSDictionary = [ShareItemReader.preprocessingResultsKey: ["url": "https://example.com/b", "title": "B"]]
        let content = await (try reader(test)).read([entry(NSItemProvider(item: results, typeIdentifier: "com.apple.property-list"))])
        #expect(content.links == [SharedLink(url: URL(string: "https://example.com/b")!, title: "B")])
    }

    @Test func anAddressThatIsAllTheHostGaveAsTitleHasNoTitle() {
        let item = NSExtensionItem()
        item.attributedContentText = NSAttributedString(string: "https://example.com")
        #expect(ShareItemReader.title(of: item) == nil)
        item.attributedTitle = NSAttributedString(string: " Real title ")
        #expect(ShareItemReader.title(of: item) == "Real title")
    }

    @Test func staleNamesAreMadeSafe() {
        #expect(ShareItemReader.sanitized("a/b:c\\d.pdf") == "a_b_c_d.pdf")
        #expect(ShareItemReader.sanitized(String(repeating: "x", count: 300)).count == 120)
    }

    @Test func aNamelessCopyGetsTheSuggestedNameAndExtension() {
        let nameless = URL(fileURLWithPath: "/tmp/abc")
        #expect(ShareItemReader.displayName(for: nameless, type: .jpeg, suggestedName: "Beach") == "Beach.jpeg")
        #expect(ShareItemReader.displayName(for: nameless, type: .jpeg, suggestedName: nil) == "abc.jpeg")
        let named = URL(fileURLWithPath: "/tmp/x/IMG_1.HEIC")
        #expect(ShareItemReader.displayName(for: named, type: .heic, suggestedName: nil) == "IMG_1.HEIC")
        #expect(ShareItemReader.displayName(for: named, type: .heic, suggestedName: "Beach.heic") == "Beach.heic")
    }
}
