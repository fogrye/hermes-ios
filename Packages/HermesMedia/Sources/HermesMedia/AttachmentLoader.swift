import Foundation
import HermesCore
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

public enum AttachmentError: Error, Equatable, Sendable {
    /// The file exceeds `limit` bytes.
    case tooLarge(limit: Int)
    case unreadable
    /// The item cannot be attached (e.g. a folder).
    case unsupported
}

extension AttachmentError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .tooLarge(let limit): "That file is larger than \(limit / 1_048_576) MB."
        case .unreadable: "That file couldn't be read."
        case .unsupported: "That kind of item can't be attached."
        }
    }
}

/// Turns picker results into `PendingAttachment`s: images are downscaled and re-encoded, everything else is passed through.
public enum AttachmentLoader {
    /// Per-file upload limit.
    public static let maxFileSize = 25 * 1_048_576

    /// Photo-picker items are loaded as a file copy first (so non-image items can be size-checked before being read, and
    /// images are memory-mapped rather than loaded whole). Items that don't offer a file representation fall back to `Data`.
    /// Images are not rejected by *input* size — a 48 MP photo or ProRAW is downscaled — only by encoded output size.
    public static func load(_ item: PhotosPickerItem) async throws -> PendingAttachment {
        let type = item.supportedContentTypes.first { $0.conforms(to: .image) } ?? item.supportedContentTypes.first
        let fallbackName = "photo.\(type?.preferredFilenameExtension ?? "bin")"

        if let picked = try await loadPickedFile(item) {
            defer { try? FileManager.default.removeItem(at: picked.url.deletingLastPathComponent()) }
            let name = picked.url.pathExtension.isEmpty ? fallbackName : picked.url.lastPathComponent
            let fileType = UTType(filenameExtension: picked.url.pathExtension) ?? type
            return try attachment(fileAt: picked.url, filename: name, type: fileType, imageSizeLimited: false)
        }

        let data: Data?
        do {
            data = try await item.loadTransferable(type: Data.self)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw AttachmentError.unreadable
        }
        guard let data else { throw AttachmentError.unreadable }
        let isImage = type?.conforms(to: .image) ?? false
        if isImage, let attachment = try? image(from: data, filename: fallbackName) {
            return attachment
        }
        guard !isImage else { throw AttachmentError.unreadable }
        return try file(data: data, filename: fallbackName, mimeType: type?.preferredMIMEType ?? "application/octet-stream")
    }

    /// The most a picture may weigh to go as one WebSocket frame: the server closes a socket that says nothing for a minute
    /// behind one frame, and this much gets through at 9 kB/s.
    public static let socketPictureBytes = 400_000

    /// `attachment` as it can go over the socket: a picture above `socketPictureBytes` becomes a smaller JPEG.
    @concurrent
    public static func fittingSocket(_ attachment: PendingAttachment) async -> PendingAttachment {
        guard attachment.kind == .image, attachment.data.count > socketPictureBytes,
              let data = ImagePipeline.compact(attachment.data, maxBytes: socketPictureBytes) else { return attachment }
        var smaller = attachment
        smaller.data = data
        smaller.mimeType = "image/jpeg"
        smaller.filename = ImagePipeline.filename(attachment.filename, extension: "jpg")
        return smaller
    }

    public static func load(fileURL: URL) throws -> PendingAttachment {
        let scoped = fileURL.startAccessingSecurityScopedResource()
        defer { if scoped { fileURL.stopAccessingSecurityScopedResource() } }
        if (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            throw AttachmentError.unsupported
        }
        return try attachment(
            fileAt: fileURL, filename: fileURL.lastPathComponent,
            type: UTType(filenameExtension: fileURL.pathExtension), imageSizeLimited: true)
    }

    /// A file another app shared into Hermes, staged under the name the user knows it by. Like a picked photo, an image
    /// is not rejected by its input size (it is shrunk); any other file is limited to `maxFileSize`.
    public static func load(sharedFileAt url: URL, filename: String) throws -> PendingAttachment {
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { throw AttachmentError.unsupported }
        return try attachment(fileAt: url, filename: filename, type: UTType(filenameExtension: url.pathExtension), imageSizeLimited: false)
    }

    #if canImport(UIKit)
    /// A camera capture: orientation is baked in, the long edge limited, and the result encoded exactly once.
    /// `nil` when the image can't be processed.
    public static func load(image: UIImage) -> PendingAttachment? {
        let pixelSize = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let longEdge = max(pixelSize.width, pixelSize.height)
        guard longEdge > 0 else { return nil }
        let factor = min(1, CGFloat(ImagePipeline.maxLongEdge) / longEdge)
        let target = CGSize(width: max(1, (pixelSize.width * factor).rounded()), height: max(1, (pixelSize.height * factor).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let upright = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        guard let cgImage = upright.cgImage, let processed = try? ImagePipeline.process(cgImage) else { return nil }
        return try? attachment(from: processed, filename: "photo")
    }
    #endif

    // MARK: - Internals

    /// Reads `url`. The 25 MB limit is checked from file metadata before reading and again on the bytes (metadata can be
    /// missing); images skip it when `imageSizeLimited` is false because they are shrunk before upload.
    static func attachment(fileAt url: URL, filename: String, type: UTType?, imageSizeLimited: Bool) throws -> PendingAttachment {
        let isImage = type?.conforms(to: .image) == true
        let limited = !isImage || imageSizeLimited
        if limited, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > maxFileSize {
            throw AttachmentError.tooLarge(limit: maxFileSize)
        }
        let data: Data
        do {
            data = try Data(contentsOf: url, options: isImage ? .mappedIfSafe : [])
        } catch {
            throw AttachmentError.unreadable
        }
        if limited, data.count > maxFileSize { throw AttachmentError.tooLarge(limit: maxFileSize) }
        if isImage, let attachment = try? image(from: data, filename: filename) {
            return attachment
        }
        return try file(data: data, filename: filename, mimeType: type?.preferredMIMEType ?? "application/octet-stream")
    }

    static func image(from data: Data, filename: String) throws -> PendingAttachment {
        try attachment(from: ImagePipeline.process(data), filename: filename)
    }

    static func attachment(from processed: ProcessedImage, filename: String) throws -> PendingAttachment {
        guard processed.data.count <= maxFileSize else { throw AttachmentError.tooLarge(limit: maxFileSize) }
        return PendingAttachment(
            kind: .image,
            data: processed.data,
            filename: ImagePipeline.filename(filename, extension: processed.fileExtension),
            mimeType: processed.mimeType,
            thumbnail: processed.thumbnail
        )
    }

    static func file(data: Data, filename: String, mimeType: String) throws -> PendingAttachment {
        guard data.count <= maxFileSize else { throw AttachmentError.tooLarge(limit: maxFileSize) }
        return PendingAttachment(kind: .file, data: data, filename: filename, mimeType: mimeType)
    }

    private static func loadPickedFile(_ item: PhotosPickerItem) async throws -> PickedFile? {
        do {
            return try await item.loadTransferable(type: PickedFile.self)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil // no file representation: caller falls back to `Data`
        }
    }
}

/// A picker item copied to a private temporary directory (the system deletes the original when the import closure returns).
private struct PickedFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .item) { received in
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hermes-picked-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let copy = directory.appendingPathComponent(received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return Self(url: copy)
        }
    }
}
