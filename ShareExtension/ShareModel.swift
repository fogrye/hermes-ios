import Foundation
import HermesShare
import Observation

/// Where the sheet will send the share: a new chat with an agent, an existing chat, an agent's Bot Chat or a group chat.
enum DestinationChoice: Hashable {
    case newChat(ShareContext.Agent)
    case chat(ShareContext.Chat)
    case botChat(ShareContext.Agent)
    case room(ShareContext.GroupChat)

    /// The destination as the app reads it, stamped with the gateway the choice was made from.
    func shareDestination(serverID: String?) -> ShareDestination {
        switch self {
        case let .newChat(agent): agent.newChatDestination(serverID: serverID)
        case let .chat(chat): chat.destination(serverID: serverID)
        case let .botChat(agent): agent.botChatDestination(serverID: serverID)
        case let .room(room): room.destination(serverID: serverID)
        }
    }

    /// The identifier of the picker's row for this choice.
    var rowIdentifier: String {
        switch self {
        case let .newChat(agent): "share.destination.new.\(agent.id)"
        case let .chat(chat): "share.destination.chat.\(chat.id)"
        case let .botChat(agent): "share.destination.bot.\(agent.id)"
        case let .room(room): "share.destination.room.\(room.roomID)"
        }
    }

    var title: String {
        switch self {
        case let .newChat(agent): "New chat with \(agent.title)"
        case let .chat(chat): chat.title
        case let .botChat(agent): agent.title
        case let .room(room): room.name
        }
    }

    var subtitle: String? {
        switch self {
        case .newChat: nil
        case let .chat(chat): chat.agentTitle
        case .botChat: "Bot Chat"
        case let .room(room): room.subtitle
        }
    }

    /// The file of the picture a single face shows; a group chat draws its members' faces instead.
    var avatarFile: String? {
        switch self {
        case let .newChat(agent), let .botChat(agent): agent.avatarFile
        case let .chat(chat): chat.avatarFile
        case .room: nil
        }
    }

    /// What the avatar shows when it has no picture.
    var initialSource: String {
        switch self {
        case let .newChat(agent), let .botChat(agent): agent.title
        case let .chat(chat): chat.agentTitle ?? chat.title
        case let .room(room): room.name
        }
    }
}

extension ShareContext.GroupChat {
    /// "Group Chat · 3 bots": the line under the name.
    var subtitle: String { "Group Chat · \(members.count) \(members.count == 1 ? "bot" : "bots")" }
}

/// The sheet's state: whether it can send at all, what is being shared and where it goes. It reads the share while the
/// sheet is already on screen; every row it will show is laid out from what the providers advertise, so reading only
/// fills rows in.
@MainActor
@Observable
final class ShareModel {
    /// What the sheet needs from its host: closing, and opening the app.
    struct Host {
        var complete: () -> Void
        var cancel: () -> Void
        var openApp: (URL) async -> Bool
    }

    enum Access: Equatable {
        case ready
        /// The app says nobody is signed in.
        case signedOut
        /// No snapshot: the app has not run since it was installed (or the App Group is missing).
        case notSetUp
    }

    let access: Access
    let context: ShareContext
    let container: ShareContainer?
    let previews: [ShareItemReader.Preview]
    @ObservationIgnored private let source: ShareItemReader.Source
    @ObservationIgnored private let host: Host
    @ObservationIgnored private let store: ShareImportStore?
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let shareID = UUID().uuidString
    @ObservationIgnored private var readTask: Task<Void, Never>?

    /// `nil` until the share is read.
    private(set) var content: ShareContent?
    private(set) var destination: DestinationChoice
    var message = ""
    private(set) var isSending = false
    /// The share is saved for the app but the app could not be opened from here.
    private(set) var savedWithoutOpening = false

    init(items: [NSExtensionItem], container: ShareContainer? = .live(), host: Host) {
        source = ShareItemReader.Source(items: items)
        self.host = host
        self.container = container
        store = container.map(ShareImportStore.init(container:))
        defaults = UserDefaults(suiteName: ShareContainer.appGroup)
        previews = ShareItemReader.preview(of: items)
        let snapshot = container.flatMap { ShareContextStore(container: $0).read() }
        context = snapshot ?? .signedOut()
        access = switch snapshot {
        case nil: .notSetUp
        case let snapshot? where snapshot.signedIn: .ready
        default: .signedOut
        }
        destination = .newChat(Self.defaultAgent(in: context, remembered: defaults?.string(forKey: Self.lastAgentKey)))
    }

    // MARK: Reading

    /// Starts reading the share into the staging folder. Idempotent.
    func start() {
        guard readTask == nil, access == .ready, let store else { return }
        readTask = Task { [source, shareID] in
            guard let directory = try? store.beginStaging(id: shareID) else {
                content = ShareContent.unreadable
                return
            }
            let result = await ShareItemReader(stagingDirectory: directory).read(source)
            content = result
        }
    }

    var isReading: Bool { access == .ready && content == nil }

    /// Rows for the links and text that were shared, in the order the providers advertised them.
    var linkCount: Int { previews.count { $0.kind == .link } }
    var textCount: Int { previews.count { $0.kind == .text } }
    /// Chips: one per advertised file or image (a chip stays in place when its file turns out unusable).
    var attachmentSlots: [ShareItemReader.Preview] { previews.filter { [.image, .file, .unsupported].contains($0.kind) } }

    /// The `index`th link read from the share; `nil` while reading, or when that provider turned out to hold none.
    func link(at index: Int) -> SharedLink? {
        guard let links = content?.links, links.indices.contains(index) else { return nil }
        return links[index]
    }

    func text(at index: Int) -> String? {
        guard let texts = content?.texts, texts.indices.contains(index) else { return nil }
        return texts[index]
    }

    var composedText: String {
        ShareDraft.compose(message: message, texts: content?.texts ?? [], links: content?.links ?? [])
    }

    /// Something is there to send: text, a link or a file the reader took.
    var hasSendableContent: Bool {
        guard let content else { return false }
        return !content.isEmpty || !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var canSend: Bool { access == .ready && !isSending && !isReading && hasSendableContent }

    func remove(_ attachment: ShareAttachment) {
        guard var current = content, let index = current.attachments.firstIndex(of: attachment) else { return }
        current.attachments.remove(at: index)
        current.thumbnails[attachment.storedName] = nil
        content = current
        if let store, let directory = try? store.stagingDirectory(forShare: shareID) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(attachment.storedName).deletingLastPathComponent())
        }
    }

    // MARK: Choosing

    func choose(_ choice: DestinationChoice) {
        destination = choice
    }

    static let lastAgentKey = "share.lastAgent"

    /// The agent the last share went to when it is still there, else the default agent.
    static func defaultAgent(in context: ShareContext, remembered: String?) -> ShareContext.Agent {
        if let remembered, let agent = context.agents.first(where: { ($0.profile ?? "") == remembered }) { return agent }
        return context.agents.first { $0.profile == nil } ?? context.agents.first ?? ShareContext.Agent(profile: nil, title: "Hermes")
    }

    // MARK: Sending

    /// Hands the share to the app and opens it. `autoSend` lets the app send the message once its files are loaded;
    /// otherwise it lands in the chat's composer.
    func hand(autoSend: Bool) async {
        guard canSend, let store, let content else { return }
        isSending = true
        let manifest = ShareImport(
            id: shareID, destination: destination.shareDestination(serverID: context.serverID), text: composedText,
            attachments: content.attachments,
            autoSend: autoSend
        )
        do {
            try store.commit(manifest)
        } catch {
            isSending = false
            return
        }
        if case let .newChat(agent) = destination { defaults?.set(agent.profile ?? "", forKey: Self.lastAgentKey) }
        if await host.openApp(ShareDeepLink.url(forShare: shareID)) {
            host.complete()
        } else {
            savedWithoutOpening = true
            isSending = false
        }
    }

    /// Cancel: nothing stays behind.
    func cancel() {
        readTask?.cancel()
        store?.abandonStaging(id: shareID)
        host.cancel()
    }

    /// Done after "saved for Hermes".
    func finish() {
        host.complete()
    }

    /// Opens the app without a share (signed out, not set up).
    func openApp() async {
        _ = await host.openApp(URL(string: "\(ShareDeepLink.scheme)://")!)
        host.complete()
    }

    // MARK: Thumbnails

    func thumbnail(for attachment: ShareAttachment) -> Data? {
        content?.thumbnails[attachment.storedName]
    }
}

extension ShareContent {
    /// The share could not even be staged (no room in the App Group).
    static var unreadable: ShareContent {
        var content = ShareContent()
        content.skipped = [ShareSkippedItem(filename: nil, reason: .unreadable)]
        return content
    }
}
