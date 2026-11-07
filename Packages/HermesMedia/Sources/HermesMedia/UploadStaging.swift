import Foundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

/// A file on its way to a folder on the host: copied into its own temporary directory under the name it will have there,
/// so it can be read again and again (a retry, a name collision) and deleted when the upload is over. Nothing is read into
/// memory.
public struct StagedUpload: Hashable, Sendable {
    /// The staged copy.
    public let url: URL
    /// The name the file gets in the folder.
    public let filename: String
    public let size: Int64

    public init(url: URL, filename: String, size: Int64) {
        self.url = url
        self.filename = filename
        self.size = size
    }

    /// Deletes the staged copy (the directory that holds it).
    public func remove() {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}

public enum UploadStagingError: Error, Equatable, Sendable {
    case unreadable
    /// A folder cannot be uploaded.
    case isFolder
}

extension UploadStagingError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .unreadable: "That file couldn't be read."
        case .isFolder: "A folder can't be uploaded."
        }
    }
}

/// Turns what the pickers hand over (photo library items, files, camera captures) into `StagedUpload`s. Unlike
/// `AttachmentLoader`, nothing is shrunk, re-encoded or limited here: the file goes up as it is.
public enum UploadStaging {
    /// A photo or video picked from the library, as the original file.
    public static func stage(_ item: PhotosPickerItem) async throws -> StagedUpload {
        let type = item.supportedContentTypes.first { $0.conforms(to: .image) || $0.conforms(to: .movie) }
            ?? item.supportedContentTypes.first
        do {
            if let picked = try await item.loadTransferable(type: PickedMedia.self) {
                let name = picked.url.pathExtension.isEmpty
                    ? fallbackName(for: type)
                    : picked.url.lastPathComponent
                return try adopt(picked.url, as: name)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // No file representation: fall back to the bytes.
        }
        guard let data = try? await item.loadTransferable(type: Data.self) else { throw UploadStagingError.unreadable }
        let directory = try makeDirectory()
        let name = fallbackName(for: type)
        let url = directory.appendingPathComponent(name)
        do { try data.write(to: url) } catch { throw UploadStagingError.unreadable }
        return StagedUpload(url: url, filename: name, size: Int64(data.count))
    }

    /// A file from the document picker (security-scoped).
    public static func stage(fileURL: URL) throws -> StagedUpload {
        let scoped = fileURL.startAccessingSecurityScopedResource()
        defer { if scoped { fileURL.stopAccessingSecurityScopedResource() } }
        if (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { throw UploadStagingError.isFolder }
        return try copy(fileURL, as: fileURL.lastPathComponent)
    }

    #if canImport(UIKit)
    /// A camera capture as a JPEG at full resolution (orientation recorded in the file).
    public static func stage(image: UIImage, date: Date = .now) throws -> StagedUpload {
        guard let data = image.jpegData(compressionQuality: 0.9) else { throw UploadStagingError.unreadable }
        let directory = try makeDirectory()
        let name = "Photo \(nameStamp(date)).jpg"
        let url = directory.appendingPathComponent(name)
        do { try data.write(to: url) } catch { throw UploadStagingError.unreadable }
        return StagedUpload(url: url, filename: name, size: Int64(data.count))
    }
    #endif

    // MARK: Internals

    static func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hermes-upload-source-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw UploadStagingError.unreadable
        }
        return directory
    }

    /// Copies `source` into a staging directory under `name`.
    static func copy(_ source: URL, as name: String) throws -> StagedUpload {
        let directory = try makeDirectory()
        let url = directory.appendingPathComponent(name)
        do { try FileManager.default.copyItem(at: source, to: url) } catch {
            try? FileManager.default.removeItem(at: directory)
            throw UploadStagingError.unreadable
        }
        return try describe(url, name: name)
    }

    /// Takes over a file the system already copied for us (a picker import), renaming it when needed.
    private static func adopt(_ url: URL, as name: String) throws -> StagedUpload {
        if url.lastPathComponent == name { return try describe(url, name: name) }
        let renamed = url.deletingLastPathComponent().appendingPathComponent(name)
        do { try FileManager.default.moveItem(at: url, to: renamed) } catch { throw UploadStagingError.unreadable }
        return try describe(renamed, name: name)
    }

    private static func describe(_ url: URL, name: String) throws -> StagedUpload {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw UploadStagingError.unreadable }
        return StagedUpload(url: url, filename: name, size: Int64(size))
    }

    static func fallbackName(for type: UTType?, date: Date = .now) -> String {
        let stem = type?.conforms(to: .movie) == true ? "Video" : "Photo"
        return "\(stem) \(nameStamp(date)).\(type?.preferredFilenameExtension ?? "bin")"
    }

    /// `2026-11-07 at 19.55.12`: no characters a file system or the server dislikes.
    static func nameStamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return formatter.string(from: date)
    }
}

/// A picker item copied to a private temporary directory (the system deletes the original when the import closure returns).
private struct PickedMedia: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .item) { received in
            let directory = try UploadStaging.makeDirectory()
            let copy = directory.appendingPathComponent(received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return Self(url: copy)
        }
    }
}
