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
    /// images are memory-mapped rather than loaded whole), else as `Data`; both are tried twice before giving up with
    /// what each answered (`AttachmentLoadFailure`).
    /// Images are not rejected by *input* size — a 48 MP photo or ProRAW is downscaled — only by encoded output size.
    public static func load(_ item: PhotosPickerItem) async throws -> PendingAttachment {
        try await load(picked: item)
    }

    static func load(picked source: some PickedSource) async throws -> PendingAttachment {
        let type = source.preferredType
        let isImage = type?.conforms(to: .image) == true
        let fallbackName = "photo.\(type?.preferredFilenameExtension ?? "bin")"
        var failure = AttachmentLoadFailure(
            types: source.supportedContentTypes.map(\.identifier), attempts: [], reason: "The system offered nothing."
        )
        failure.subject = isImage ? "photo" : "file"

        // `nil`: this way failed and the next one is tried.
        func attempt(_ path: String, _ load: () async throws -> PendingAttachment?) async throws -> PendingAttachment? {
            do {
                if let attachment = try await load() { return attachment }
                failure.attempts.append(.init(path: path, domain: "Hermes", code: 0))
            } catch let error as CancellationError {
                throw error
            } catch AttachmentError.tooLarge(let limit) {
                throw AttachmentError.tooLarge(limit: limit)
            } catch AttachmentError.unreadable {
                failure.attempts.append(.init(path: path + "+decode", domain: "Hermes", code: 1))
                failure.reason = "It is no picture that can be opened."
            } catch {
                failure.attempts.append(AttachmentLoadFailure.attempt(path, error))
                failure.reason = error.localizedDescription
            }
            return nil
        }

        for _ in 0..<2 {
            let fromFile = try await attempt("file") {
                guard let url = try await source.pickedFile() else { return nil }
                defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                let name = url.pathExtension.isEmpty ? fallbackName : url.lastPathComponent
                if isImage { return try image(from: Data(contentsOf: url, options: .mappedIfSafe), filename: name) }
                return try attachment(
                    fileAt: url, filename: name, type: UTType(filenameExtension: url.pathExtension) ?? type, imageSizeLimited: false
                )
            }
            if let fromFile { return fromFile }
            let fromData = try await attempt("data") {
                guard let data = try await source.pickedData() else { return nil }
                if isImage { return try image(from: data, filename: fallbackName) }
                return try file(data: data, filename: fallbackName, mimeType: type?.preferredMIMEType ?? "application/octet-stream")
            }
            if let fromData { return fromData }
        }
        throw failure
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
            throw AttachmentLoadFailure(
                types: [type?.identifier ?? "unknown"], attempts: [AttachmentLoadFailure.attempt("read", error)],
                reason: error.localizedDescription
            )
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
}
