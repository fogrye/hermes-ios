import CoreTransferable
import Foundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// What a photo-library selection can hand over. `PhotosPickerItem` is the one in the app; tests script their own.
protocol PickedSource: Sendable {
    var supportedContentTypes: [UTType] { get }
    /// A private copy of the item's file, in a directory of its own.
    func pickedFile() async throws -> URL?
    func pickedData() async throws -> Data?
}

extension PickedSource {
    /// The type the item is loaded and named by.
    var preferredType: UTType? {
        supportedContentTypes.first { $0.conforms(to: .image) || $0.conforms(to: .movie) } ?? supportedContentTypes.first
    }
}

extension PhotosPickerItem: PickedSource {
    /// The file is asked for by what it is. A request for "any item" hands over a Live Photo as its bundle (a folder with
    /// the still and the movie), although `supportedContentTypes` names the picture only.
    func pickedFile() async throws -> URL? {
        if preferredType?.conforms(to: .image) == true { return try await loadTransferable(type: PickedImageFile.self)?.url }
        if preferredType?.conforms(to: .movie) == true { return try await loadTransferable(type: PickedMovieFile.self)?.url }
        return try await loadTransferable(type: PickedAnyFile.self)?.url
    }

    func pickedData() async throws -> Data? {
        try await loadTransferable(type: Data.self)
    }
}

struct PickedImageFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { try Self(url: privateCopy($0)) }
    }
}

struct PickedMovieFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try Self(url: privateCopy($0)) }
    }
}

struct PickedAnyFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .item) { try Self(url: privateCopy($0)) }
    }
}

/// The system deletes the received file when the import closure returns.
private func privateCopy(_ received: ReceivedTransferredFile) throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hermes-picked-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let copy = directory.appendingPathComponent(received.file.lastPathComponent)
    try FileManager.default.copyItem(at: received.file, to: copy)
    return copy
}
