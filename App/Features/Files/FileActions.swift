import HermesCore
import SwiftUI
import UIKit

/// What a file can be made to do: share, save to Files, copy its path or its picture. Every action that needs the bytes
/// downloads them first (the row shows the progress) and hands the temporary file to a system presenter.
@MainActor
struct FileActions {
    let store: FilesStore
    /// Reports a failure (a toast on the screen that asked).
    let fail: (String) -> Void

    func share(_ entry: FileEntry) async {
        guard let url = await fetch(entry) else { return }
        guard let top = InAppBrowser.topViewController() else { return }
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
        controller.popoverPresentationController?.sourceView = top.view
        top.present(controller, animated: true)
    }

    /// The system's "Save to Files" picker (a copy goes where the user picks).
    func saveToFiles(_ entry: FileEntry) async {
        guard let url = await fetch(entry) else { return }
        guard let top = InAppBrowser.topViewController() else { return }
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        let cleaner = ExportCleaner(directory: url.deletingLastPathComponent())
        picker.delegate = cleaner
        objc_setAssociatedObject(picker, ExportCleaner.key, cleaner, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        top.present(picker, animated: true)
    }

    /// The picture on the pasteboard.
    func copyImage(_ entry: FileEntry) async -> ToastMessage? {
        guard let data = await imageData(entry) else { return nil }
        return ImageActions.copy(data: data)
    }

    /// The picture in the photo library.
    func saveImageToPhotos(_ entry: FileEntry) async -> ToastMessage? {
        guard let data = await imageData(entry) else { return nil }
        return await ImageActions.save(data: data)
    }

    private func imageData(_ entry: FileEntry) async -> Data? {
        guard let url = await fetch(entry) else { return nil }
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        return await Task.detached { try? Data(contentsOf: url) }.value
    }

    func copyPath(_ entry: FileEntry) {
        UIPasteboard.general.string = entry.path
    }

    /// Cancels the download of `entry` that is in flight.
    func cancelDownload(_ entry: FileEntry) {
        store.cancelDownload(entry.path)
    }

    private func fetch(_ entry: FileEntry) async -> URL? {
        do {
            return try await store.download(entry)
        } catch is CancellationError {
            return nil
        } catch {
            fail(FilesErrorText.describe(error))
            return nil
        }
    }
}

/// Removes the downloaded copy once the Save to Files picker is done with it.
private final class ExportCleaner: NSObject, UIDocumentPickerDelegate {
    static let key = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    let directory: URL

    init(directory: URL) { self.directory = directory }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        try? FileManager.default.removeItem(at: directory)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        try? FileManager.default.removeItem(at: directory)
    }
}
