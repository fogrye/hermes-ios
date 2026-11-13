import Foundation
import HermesCore

/// What a chat keeps while it decides whether its messages have been read (`ChatViewModel+ReadMark`).
struct ReadMark {
    /// What the transcript was when the server last heard that it was read, or (until then) when this screen got the
    /// server's copy of it: new rows, a turn that began or ended make it differ.
    struct Signature: Equatable {
        var count: Int
        var lastID: String?
        var running: Bool
    }

    /// The last row is on screen, the screen is shown and the app is in front.
    var endVisible = false
    /// The server's copy of the chat is on screen (the cached copy, drawn first, may lack what another client wrote since).
    var hasServerCopy = false
    var signature: Signature?
    /// The transcript changed since the watcher last looked.
    var dirty = false
    var watcher: Task<Void, Never>?
}

/// When a chat is read.
///
/// The Chats list's dot is the server's own flag: `unread` is true while the chat's last activity is newer than its
/// `last_read_at` watermark (`SessionDB.session_unread`), so another client's new turn lights it for every client, and only a
/// write of the watermark (`PATCH /api/sessions/<id>` with `unread: false`) puts it out. Hermes Desktop writes it when a chat
/// is opened (`clearUnreadOnOpen`) and only if the row says unread. This app never wrote it but for the row menu's "Mark as
/// Read", so a chat that was read here stayed unread on the server, and in the list, for good.
///
/// Here a chat is read when its newest message has been in front of the reader: the end of the transcript is on screen
/// (`EndSignal`, from the transcript), the server's copy of the chat is what is drawn, and the transcript has been still for
/// a moment (`readDwell`: a streaming reply keeps pushing it back). That is
///
/// - the chat opened at its end (or short enough to fit), once the server's copy has landed;
/// - the reader scrolling to the end (or the jump button) in a chat that was reopened in the middle;
/// - a message another client sent (or a turn that ended) while the end is on screen: read again, so it never lights the list;
/// - the screen being left (or the app going away) with the end on screen: read at once, without waiting for the moment.
///
/// What was not on screen is not read: a chat reopened in the middle stays unread until the end is reached, and rows that
/// arrive while the reader is up in the chat leave it unread. Nothing is written when the row is already read and the
/// transcript is what it was (a title or other metadata change adds no message; opening a read chat costs no request).
/// The list reads the row at once (`ChatListViewModel.markRead`), the server keeps it across a relaunch and tells the other
/// clients; a failed write puts the dot back and is tried again at the next look at the end.
extension ChatViewModel {
    /// How long the end of the transcript has to stay on screen, still, before the chat counts as read.
    nonisolated static let readDwell: Duration = .milliseconds(600)

    /// The transcript tells whether the last row is in front of the reader.
    func endSignal(_ signal: EndSignal) {
        switch signal {
        case .visible:
            readMark.endVisible = true
            readMark.dirty = true
            startReadWatcher()
        case .hidden:
            readMark.endVisible = false
            stopReadWatcher()
        case .left:
            let wasVisible = readMark.endVisible
            readMark.endVisible = false
            stopReadWatcher()
            if wasVisible { Task { await markReadNow() } }
        }
    }

    /// The server's copy of the chat is on screen. What it holds is what the reader has been shown, unless the list says it is
    /// unread; a chat the list does not know (a Bot Chat, a link) has no word on it, so its first look at the end is written.
    func noteServerCopyShown() {
        readMark.hasServerCopy = true
        if readMark.signature == nil, let key = cacheKey, context.knownSession(key) != nil { readMark.signature = readSignature }
    }

    /// Called with every change of the transcript: content that arrives while the end is on screen is seen there.
    func noteReadContentChange() {
        guard readMark.endVisible else { return }
        readMark.dirty = true
        startReadWatcher()
    }

    private var readSignature: ReadMark.Signature {
        ReadMark.Signature(count: transcript.items.count, lastID: transcript.items.last?.id, running: transcript.isRunning)
    }

    private var canMarkRead: Bool {
        readMark.hasServerCopy && storedSessionID != nil && phase == .ready
    }

    private func stopReadWatcher() {
        readMark.watcher?.cancel()
        readMark.watcher = nil
    }

    /// One watcher at a time: it waits until the transcript has been still for `readDwell` with the end on screen, then reads.
    private func startReadWatcher() {
        guard readMark.watcher == nil, canMarkRead else { return }
        readMark.watcher = Task { [weak self] in
            while true {
                guard let self else { return }
                readMark.dirty = false
                try? await sleep(Self.readDwell)
                guard !Task.isCancelled, readMark.endVisible else { return }
                if readMark.dirty { continue }
                readMark.watcher = nil
                await markReadNow()
                return
            }
        }
    }

    /// The newest message has been seen: the list and the server read the chat, unless both already say so.
    func markReadNow() async {
        guard canMarkRead, let key = cacheKey else { return }
        let signature = readSignature
        guard context.knownSession(key)?.unread == true || signature != readMark.signature else { return }
        let previous = readMark.signature
        readMark.signature = signature
        if await !context.markRead(key), readMark.signature == signature { readMark.signature = previous }
    }
}
