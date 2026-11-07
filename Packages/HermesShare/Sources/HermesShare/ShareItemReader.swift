import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What a share held, read: the pieces of text, the links and the files already copied into the staging folder.
public struct ShareContent: Sendable {
    public var texts: [String] = []
    public var links: [SharedLink] = []
    public var attachments: [ShareAttachment] = []
    /// A small JPEG per staged image, by `storedName`, for the sheet's chips.
    public var thumbnails: [String: Data] = [:]
    public var skipped: [ShareSkippedItem] = []

    public init() {}

    public var isEmpty: Bool { texts.isEmpty && links.isEmpty && attachments.isEmpty }
}

/// Turns what another app shares (`NSItemProvider`s) into `ShareContent`. Files are copied straight from the system's
/// temporary copy into `stagingDirectory` and never held in memory; the largest thing the reader keeps is a thumbnail.
public struct ShareItemReader: Sendable {
    public let stagingDirectory: URL

    public init(stagingDirectory: URL) {
        self.stagingDirectory = stagingDirectory
    }

    /// One shared thing and what the host said about its item (a page's title).
    struct Entry: @unchecked Sendable { // NSItemProvider is only used from the reading task
        var provider: NSItemProvider
        var title: String?
    }

    /// What the host handed the extension. The items are not `Sendable`; they are only ever read by the one task that
    /// reads the share.
    public struct Source: @unchecked Sendable { // read by one task only
        public let items: [NSExtensionItem]

        public init(items: [NSExtensionItem]) {
            self.items = items
        }
    }

    public func read(_ source: Source) async -> ShareContent {
        var entries: [Entry] = []
        for item in source.items {
            let title = Self.title(of: item)
            for provider in item.attachments ?? [] { entries.append(Entry(provider: provider, title: title)) }
        }
        return await read(entries)
    }

    func read(_ entries: [Entry]) async -> ShareContent {
        var content = ShareContent()
        let pageDetails = await Self.pageDetails(in: entries)
        var counter = 0
        for entry in entries {
            let provider = entry.provider
            switch Self.classify(provider) {
            case .page:
                continue // read above
            case .image(let type), .file(let type):
                guard content.attachments.count < ShareLimits.maxAttachments else {
                    content.skipped.append(ShareSkippedItem(filename: provider.suggestedName, reason: .overLimit))
                    continue
                }
                counter += 1
                await stage(provider, as: type, index: counter, into: &content)
            case .link:
                if let url = await Self.loadURL(from: provider) {
                    content.links.append(SharedLink(url: url, title: entry.title))
                }
            case .text(let type):
                guard let text = await Self.loadText(from: provider, type: type) else { continue }
                if text.count > ShareLimits.maxInlineTextLength {
                    counter += 1
                    stageText(text, index: counter, into: &content)
                } else {
                    content.texts.append(text)
                }
            case .unsupported:
                content.skipped.append(ShareSkippedItem(filename: provider.suggestedName, reason: .unsupported))
            }
        }
        Self.merge(pageDetails, into: &content)
        return content
    }

    // MARK: Previewing

    /// What a share holds, known without loading anything: the sheet lays its rows out with it on the first frame and
    /// fills them in as the files are read.
    public struct Preview: Equatable, Sendable {
        public enum Kind: Sendable { case image, file, link, text, unsupported }
        public var kind: Kind
        public var name: String?
    }

    public static func preview(of items: [NSExtensionItem]) -> [Preview] {
        let kinds = items.flatMap { $0.attachments ?? [] }.map { ($0, classify($0)) }
        var previews: [Preview] = kinds.compactMap { provider, kind in
            switch kind {
            case .page: nil
            case .image: Preview(kind: .image, name: provider.suggestedName)
            case .file: Preview(kind: .file, name: provider.suggestedName)
            case .link: Preview(kind: .link, name: nil)
            case .text: Preview(kind: .text, name: nil)
            case .unsupported: Preview(kind: .unsupported, name: provider.suggestedName)
            }
        }
        // A page the host described but did not hand over as an address is still a link.
        if kinds.contains(where: { $0.1.isPage }), !previews.contains(where: { $0.kind == .link }) {
            previews.append(Preview(kind: .link, name: nil))
        }
        return previews
    }

    // MARK: Classifying

    enum Kind {
        case page
        case image(UTType)
        case file(UTType)
        case link
        case text(UTType)
        case unsupported
    }

    static func classify(_ provider: NSItemProvider) -> Kind {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        if types.contains(where: { $0.identifier == "com.apple.property-list" }), types.count == 1 { return .page }
        if let image = types.first(where: { $0.conforms(to: .image) }) { return .image(image) }
        // A file (Files, Mail, an app's Share → "Hermes" on a document) comes with its file URL; a note or a link does not.
        if types.contains(where: { $0.conforms(to: .fileURL) }) {
            if let content = types.first(where: { !$0.conforms(to: .url) && !$0.conforms(to: .fileURL) }) { return .file(content) }
        }
        if types.contains(where: { $0.conforms(to: .url) }) { return .link }
        if let text = types.first(where: { $0.conforms(to: .plainText) }) ?? types.first(where: { $0.conforms(to: .text) }) {
            return .text(text)
        }
        if let other = types.first(where: { $0.conforms(to: .data) || $0.conforms(to: .content) }) { return .file(other) }
        return .unsupported
    }

    // MARK: Staging

    private func stage(_ provider: NSItemProvider, as type: UTType, index: Int, into content: inout ShareContent) async {
        let isImage = type.conforms(to: .image)
        let limit = isImage ? ShareLimits.maxImageSize : ShareLimits.maxFileSize
        let directory = stagingDirectory
        let suggested = provider.suggestedName
        let outcome: Result<ShareAttachment, StageFailure> = await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                guard let url else {
                    continuation.resume(returning: .failure(.init(filename: suggested, reason: .unreadable)))
                    return
                }
                continuation.resume(
                    returning: Self.copy(
                        url, type: type, suggestedName: suggested, index: index, isImage: isImage, limit: limit, into: directory
                    )
                )
            }
        }
        switch outcome {
        case .success(let attachment):
            content.attachments.append(attachment)
            if isImage, let data = ShareThumbnail.jpeg(of: directory.appendingPathComponent(attachment.storedName), maxPixel: 240) {
                content.thumbnails[attachment.storedName] = data
            }
        case .failure(let failure):
            content.skipped.append(ShareSkippedItem(filename: failure.filename, reason: failure.reason))
        }
    }

    struct StageFailure: Error {
        var filename: String?
        var reason: ShareSkippedItem.Reason
    }

    /// Runs inside the provider's completion handler: the system's copy is gone when it returns.
    private static func copy(
        _ source: URL, type: UTType, suggestedName: String?, index: Int, isImage: Bool, limit: Int, into directory: URL
    ) -> Result<ShareAttachment, StageFailure> {
        let filename = displayName(for: source, type: type, suggestedName: suggestedName)
        if (try? source.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            return .failure(.init(filename: filename, reason: .unsupported))
        }
        let size = (try? source.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        if size > limit { return .failure(.init(filename: filename, reason: .tooLarge)) }
        let storedName = "\(index)/\(sanitized(filename))"
        let target = directory.appendingPathComponent(storedName)
        do {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: target)
        } catch {
            return .failure(.init(filename: filename, reason: .unreadable))
        }
        let copied = (try? target.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? size
        guard copied > 0 else {
            try? FileManager.default.removeItem(at: target)
            return .failure(.init(filename: filename, reason: .unreadable))
        }
        return .success(
            ShareAttachment(filename: filename, storedName: storedName, typeIdentifier: type.identifier, size: copied, isImage: isImage)
        )
    }

    private func stageText(_ text: String, index: Int, into content: inout ShareContent) {
        let filename = "Shared text.txt"
        let storedName = "\(index)/\(filename)"
        let data = Data(text.utf8)
        do {
            let target = stagingDirectory.appendingPathComponent(storedName)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target)
            content.attachments.append(
                ShareAttachment(
                    filename: filename, storedName: storedName, typeIdentifier: UTType.plainText.identifier, size: data.count,
                    isImage: false
                )
            )
        } catch {
            content.skipped.append(ShareSkippedItem(filename: filename, reason: .unreadable))
        }
    }

    // MARK: Names

    /// The name the user knows the file by: what the host app calls it (a photo's, a document's), with the staged file's
    /// extension; without one, the system's copy name ("IMG_0042.HEIC").
    static func displayName(for url: URL, type: UTType, suggestedName: String?) -> String {
        let ext = !url.pathExtension.isEmpty ? url.pathExtension : (type.preferredFilenameExtension ?? "")
        let copyName = url.lastPathComponent
        guard let suggested = suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines), !suggested.isEmpty else {
            if !copyName.isEmpty, !url.pathExtension.isEmpty { return copyName }
            let base = copyName.isEmpty ? (type.conforms(to: .image) ? "Photo" : "File") : copyName
            return ext.isEmpty ? base : base + "." + ext
        }
        if ext.isEmpty || suggested.lowercased().hasSuffix("." + ext.lowercased()) { return suggested }
        return suggested + "." + ext
    }

    static func sanitized(_ name: String) -> String {
        let cleaned = name.map { "/\\:\0".contains($0) ? "_" : $0 }.map(String.init).joined()
        return String(cleaned.prefix(120))
    }

    // MARK: Loading

    private static func loadURL(from provider: NSItemProvider) async -> URL? {
        await load(from: provider, type: .url) { item in
            if let url = item as? URL { return url }
            let string = (item as? String) ?? (item as? Data).flatMap { String(data: $0, encoding: .utf8) }
            return string.flatMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
    }

    private static func loadText(from provider: NSItemProvider, type: UTType) async -> String? {
        await load(from: provider, type: type) { item in
            if let string = item as? String { return string }
            if let attributed = item as? NSAttributedString { return attributed.string }
            if let data = item as? Data { return String(data: data, encoding: .utf8) }
            if let url = item as? URL, url.isFileURL { return try? String(contentsOf: url, encoding: .utf8) }
            return nil
        }
    }

    /// Loads the provider's item and converts it where it arrives: the item itself is not `Sendable`.
    private static func load<Value: Sendable>(
        from provider: NSItemProvider, type: UTType, convert: @escaping @Sendable (NSSecureCoding) -> Value?
    ) async -> Value? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, _ in
                continuation.resume(returning: item.flatMap(convert))
            }
        }
    }

    // MARK: Page details (Safari's preprocessing script)

    /// What Safari's preprocessing script reported: the page's title and address and the text selected on it.
    struct PageDetails: Sendable {
        var url: URL
        var title: String?
        var selection: String?
    }

    /// Safari runs `ShareExtension/Preprocessor.js` before the sheet opens and hands its answer over as a property list.
    private static func pageDetails(in entries: [Entry]) async -> [PageDetails] {
        var details: [PageDetails] = []
        for entry in entries where classify(entry.provider).isPage {
            let page = await load(from: entry.provider, type: UTType("com.apple.property-list") ?? .propertyList) { item in
                guard let dictionary = item as? [String: Any],
                      let results = dictionary[preprocessingResultsKey] as? [String: Any],
                      let address = results["url"] as? String, let url = URL(string: address) else { return nil as PageDetails? }
                let clean = { (value: Any?) -> String? in
                    (value as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
                }
                return PageDetails(url: url, title: clean(results["title"]), selection: clean(results["selection"]))
            }
            if let page { details.append(page) }
        }
        return details
    }

    static let preprocessingResultsKey = "NSExtensionJavaScriptPreprocessingResultsKey"

    /// The script's title and selection belong to the link with the same address; a page the script described and the
    /// host did not hand over as a URL still becomes a link.
    static func merge(_ details: [PageDetails], into content: inout ShareContent) {
        for page in details {
            if let index = content.links.firstIndex(where: { $0.url == page.url }) {
                content.links[index].title = page.title ?? content.links[index].title
                content.links[index].selection = page.selection
            } else {
                content.links.append(SharedLink(url: page.url, title: page.title, selection: page.selection))
            }
        }
        // The host often repeats the address as text; once is enough.
        let addresses = Set(content.links.map(\.url.absoluteString))
        content.texts.removeAll { addresses.contains($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// The title a host gave an item (Safari: the page's), unless it is just the address.
    static func title(of item: NSExtensionItem) -> String? {
        let candidates = [item.attributedTitle?.string, item.attributedContentText?.string]
        return candidates.lazy.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && !$0.hasPrefix("http") }
    }
}

extension ShareItemReader.Kind {
    var isPage: Bool {
        if case .page = self { true } else { false }
    }
}

extension ShareLimits {
    /// Images are shrunk by the app before they go up, so their limit is only a sanity bound on the copy.
    public static let maxImageSize = 100 * 1_048_576
}

/// Small JPEG previews for the sheet's chips, decoded straight to the target size.
public enum ShareThumbnail {
    public static func jpeg(of url: URL, maxPixel: Int) -> Data? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options) else { return nil }
        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
