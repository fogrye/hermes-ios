import Foundation
import HermesChat
import HermesCore

extension ChatViewModel {
    /// The page a link in this chat opens: the artifact of the file when the chat made, was given or delivered it (at the
    /// version of the turn the link is in), else a page built for the plain file. `nil` when `reference` cannot be a host file.
    nonisolated static func fileViewerLink(
        reference: ArtifactReference, source itemID: String?, in input: ArtifactsInput, set: ArtifactSet
    ) -> ArtifactLink? {
        let source = itemID.map { ArtifactSource(itemID: $0, turn: ArtifactDerivation.turn(ofItem: $0, in: input.items)) }
        return set.link(for: reference, cwd: input.folder, source: source)
    }

    /// Opens the file viewer on what `reference` names. `itemID`: the transcript item (reply, tool call, message) that holds the
    /// link. The artifacts of the chat come from the cached derivation (off the main actor the first time), so the page is
    /// complete in its first frame. `opening`: the attachment that was tapped; its thumbnail carries a spinner until the viewer
    /// is up (the derivation of a long chat takes a moment).
    func openFile(_ reference: ArtifactReference, source itemID: String?, opening: String? = nil, isPreview: Bool = false) {
        guard controls.fileViewer == nil else { return }
        if let opening { images.opening.begin(opening) }
        Task { [weak self] in
            guard let self else { return }
            defer { if let opening { images.opening.end(opening) } }
            let input = artifactsInput()
            let set = await artifactsIndex.current(for: input)
            guard controls.fileViewer == nil else { return }
            guard let link = Self.fileViewerLink(reference: reference, source: itemID, in: input, set: set) else {
                controls.notice = "Can't open \(FilePaths.name(of: reference.raw))."
                return
            }
            controls.fileViewer = FileViewerRequest(link: link, local: nil, isPreview: isPreview)
        }
    }

    /// Opens a message's attachment. One just sent has no host path yet: it opens from the copy this device kept.
    func openFile(attachment: MessageAttachment, source itemID: String) {
        guard attachment.path.hasPrefix("local:") else {
            openFile(
                ArtifactReference(kind: .attachment, raw: attachment.path, name: attachment.name), source: itemID, opening: attachment.path
            )
            return
        }
        guard controls.fileViewer == nil else { return }
        guard let data = attachment.localPreview else {
            controls.notice = "\(attachment.name) isn't on the host yet."
            return
        }
        images.opening.begin(attachment.path)
        Task { [weak self] in
            guard let self else { return }
            defer { images.opening.end(attachment.path) }
            let name = attachment.name.isEmpty ? "file" : FilePaths.name(of: attachment.name)
            let file = await Task.detached(priority: .userInitiated) { () -> URL? in
                let url = FileStaging.makeDirectory().appendingPathComponent(name)
                do {
                    try data.write(to: url)
                    return url
                } catch {
                    return nil
                }
            }.value
            guard let file, controls.fileViewer == nil else {
                if file == nil { controls.notice = "Couldn't open \(name)." }
                return
            }
            let input = artifactsInput()
            let source = ArtifactSource(itemID: itemID, turn: ArtifactDerivation.turn(ofItem: itemID, in: input.items))
            controls.fileViewer = FileViewerRequest(
                link: .onDevice(path: attachment.path, name: name, source: source), local: file
            )
        }
    }
}
