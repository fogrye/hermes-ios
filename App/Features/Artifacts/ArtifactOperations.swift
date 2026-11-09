import HermesChat
import HermesCore
import SwiftUI
import UIKit

/// What the sheet asks the chat screen to do once the sheet is gone (a sheet cannot open another sheet or move the
/// transcript under itself).
enum ArtifactsSheetAction: Equatable {
    /// Scroll the transcript to this item.
    case show(itemID: String)
    case openInFiles(path: String)
    case mention(path: String)
}

/// What can be done with one artifact: copy it, share it, save it to Files, open it, and the three ways back into the chat.
/// Every action that needs the bytes of a file downloads them first (the Files screens' own transfers, with their progress).
@MainActor
struct ArtifactOperations {
    let store: FilesStore?
    /// Reports a failure or a confirmation (a toast on the screen that asked).
    let report: (ToastMessage) -> Void
    /// Hands an action to the chat screen; the sheet closes first.
    let choose: (ArtifactsSheetAction) -> Void
    /// Mention in Chat is on offer (the chat has a composer).
    let canMention: Bool
    /// The chat can scroll to where the artifact appeared. `false` outside a chat (the file browser).
    var canShowInChat = true
    /// "Open in Files" is on offer (not in the file browser itself).
    var offersOpenInFiles = true
    /// The device's copy of a file that has no host path yet (an attachment just sent), where there is one.
    var localFile: (Artifact) -> URL? = { _ in nil }

    private var actions: FileActions? {
        store.map { store in FileActions(store: store) { report(.error($0)) } }
    }

    // MARK: What is available

    /// A file (or a picture) on the host that the Files transfers can fetch.
    func hasHostFile(_ artifact: Artifact) -> Bool { artifact.path != nil && store != nil && localFile(artifact) == nil }

    func canShowInFiles(_ artifact: Artifact) -> Bool { offersOpenInFiles && hasHostFile(artifact) }

    func canMention(_ artifact: Artifact) -> Bool { canMention && artifact.path != nil && localFile(artifact) == nil }

    /// A picture on the host: it can go to the photo library or the pasteboard as a picture.
    func isHostPicture(_ artifact: Artifact) -> Bool { hasHostFile(artifact) && artifact.fileKind == .image }

    // MARK: Copy

    func copy(_ artifact: Artifact, version: ArtifactEvent? = nil) {
        if let text = version?.content ?? artifact.latestText, artifact.path == nil {
            UIPasteboard.general.string = text
            report(.info("Copied"))
        } else if let path = artifact.path ?? artifact.url {
            UIPasteboard.general.string = path
            report(.info(artifact.path != nil ? "Path copied" : "Link copied"))
        }
    }

    func copyPath(_ artifact: Artifact) {
        guard let path = artifact.path else { return }
        UIPasteboard.general.string = path
        report(.info("Path copied"))
    }

    // MARK: Share and save

    func share(_ artifact: Artifact, state: ArtifactFileState? = nil, version: ArtifactEvent? = nil) async {
        if let local = localFile(artifact) {
            present(UIActivityViewController(activityItems: [local], applicationActivities: nil))
        } else if let url = artifact.url.flatMap(URL.init(string:)), artifact.path == nil {
            present(UIActivityViewController(activityItems: [url], applicationActivities: nil))
        } else if let entry = hostEntry(artifact, state: state), isOnHost(state), let actions {
            await actions.share(entry)
        } else if let file = exportFile(artifact, version: version) {
            let controller = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            controller.completionWithItemsHandler = { _, _, _, _ in
                try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            }
            present(controller)
        }
    }

    func saveToFiles(_ artifact: Artifact, state: ArtifactFileState? = nil, version: ArtifactEvent? = nil) async {
        if let local = localFile(artifact), let top = InAppBrowser.topViewController() {
            top.present(UIDocumentPickerViewController(forExporting: [local], asCopy: true), animated: true)
        } else if let entry = hostEntry(artifact, state: state), isOnHost(state), let actions {
            await actions.saveToFiles(entry)
        } else if let file = exportFile(artifact, version: version), let top = InAppBrowser.topViewController() {
            let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
            top.present(picker, animated: true)
        }
    }

    /// The picture of a host file on the pasteboard.
    func copyImage(_ artifact: Artifact, state: ArtifactFileState? = nil) async {
        guard let entry = hostEntry(artifact, state: state), let actions, let message = await actions.copyImage(entry) else { return }
        report(message)
    }

    /// The picture of a host file in the photo library.
    func saveToPhotos(_ artifact: Artifact, state: ArtifactFileState? = nil) async {
        guard let entry = hostEntry(artifact, state: state), let actions,
              let message = await actions.saveImageToPhotos(entry) else { return }
        report(message)
    }

    /// The host has the file (or has not been asked yet): a missing one is shared from what the chat wrote.
    private func isOnHost(_ state: ArtifactFileState?) -> Bool {
        state.map { $0.freshness != .missing && $0.freshness != .deleted } ?? true
    }

    /// The file on the host as the Files transfers see it.
    func hostEntry(_ artifact: Artifact, state: ArtifactFileState? = nil) -> FileEntry? {
        guard let path = artifact.path else { return nil }
        if let entry = state?.entry { return entry }
        return FileEntry(name: FilePaths.name(of: path), path: path, isDirectory: false)
    }

    /// A text artifact written to a temporary file named like its content, for the share sheet and Save to Files.
    private func exportFile(_ artifact: Artifact, version: ArtifactEvent?) -> URL? {
        guard let text = version?.content ?? artifact.latestText else { return nil }
        let directory = FileStaging.makeDirectory()
        let file = directory.appendingPathComponent(artifact.exportName)
        do {
            try Data(text.utf8).write(to: file)
            return file
        } catch {
            report(.error("Couldn't prepare the file."))
            return nil
        }
    }

    private func present(_ controller: UIViewController) {
        guard let top = InAppBrowser.topViewController() else { return }
        controller.popoverPresentationController?.sourceView = top.view
        top.present(controller, animated: true)
    }
}
