import Foundation
import HermesCore

/// Tells the server's plugin what this phone writes, so that notifications and Live Activity alerts are for the turns it
/// started (`fogrye/hermes-live-activity` README "Only turns this phone started"). Desktop, the TUI and this app reach Hermes
/// through the same gateway, so the server cannot tell their turns apart: only the phone knows what it sent.
///
/// **Two lists.** `sent` (`sent(_:)`) has one entry for every message that leaves this phone into a chat (typed, spoken,
/// queued, retried, regenerated, edited, steered): never throttled, never folded together, in the order they went. The
/// chats (`report(_:)`: created, branched or written into) are what a plugin that does not read `sent` goes by.
///
/// **How it is sent.** One request at a time; what is reported meanwhile goes in the next one (at most
/// `OwnSessions.batchLimit` of each list). A chat reported again within `renewAfter` is not listed again. A failed request is
/// tried again with growing pauses, its sends first. A plugin that answers "no such route" (older, or not enabled for the
/// profile) is left alone for the rest of the session. The newest `remembered` chats are kept on this device per server and
/// sent again whenever the notification registration is made anew; sends that did not get out are not kept past the launch.
@MainActor
final class OwnSessionReporter: SessionScoped {
    nonisolated static let remembered = 300
    nonisolated static let renewAfter: TimeInterval = 600
    nonisolated static let maxPause: Int = 60

    private let service: (any NotificationPushServicing)?
    private let deviceID: String
    private let store: PerServerDefaults<[String]>?
    private let sleep: Sleep
    private let now: @Sendable () -> Date

    /// The newest chats, oldest first (what is sent again after a registration).
    private var known: [String]
    private var queued: [String] = []
    /// One entry per message not yet told to the server, oldest first.
    private var sends: [String] = []
    private var sentAt: [String: Date] = [:]
    private var task: Task<Void, Never>?
    private var isUnsupported = false
    private var isStopped = false

    init(
        service: (any NotificationPushServicing)?,
        deviceID: String,
        store: PerServerDefaults<[String]>? = nil,
        sleep: @escaping Sleep = Sleeper.real,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.service = service
        self.deviceID = deviceID
        self.store = store
        self.sleep = sleep
        self.now = now
        known = store?.load() ?? []
    }

    /// This phone started (or wrote into) the chat with this stored session id.
    func report(_ sessionID: String) {
        guard service != nil, !isUnsupported, !isStopped, !sessionID.isEmpty else { return }
        remember(sessionID)
        if let last = sentAt[sessionID], now().timeIntervalSince(last) < Self.renewAfter { return }
        enqueue(sessionID)
        send()
    }

    /// A message leaves this phone for this chat now.
    func sent(_ sessionID: String) {
        guard service != nil, !isUnsupported, !isStopped, !sessionID.isEmpty else { return }
        remember(sessionID)
        sends.append(sessionID)
        // Bounded like the chats, should the server be away for a long time.
        if sends.count > Self.remembered { sends.removeFirst(sends.count - Self.remembered) }
        send()
    }

    /// The registration was made anew: the server is told every chat this device remembers.
    func resendKnown() {
        guard service != nil, !isUnsupported, !isStopped else { return }
        sentAt = [:]
        for id in known { enqueue(id) }
        send()
    }

    func stop() {
        isStopped = true
        task?.cancel()
        task = nil
        queued = []
        sends = []
    }

    // MARK: Internals

    private func remember(_ sessionID: String) {
        known.removeAll { $0 == sessionID }
        known.append(sessionID)
        if known.count > Self.remembered { known.removeFirst(known.count - Self.remembered) }
        store?.save(known)
    }

    private func enqueue(_ sessionID: String) {
        if !queued.contains(sessionID) { queued.append(sessionID) }
    }

    private func send() {
        guard task == nil, let service else { return }
        task = Task { [weak self, sleep] in
            var failures = 0
            while let self, !queued.isEmpty || !sends.isEmpty, !isStopped {
                // The batch leaves the queues and counts as sent when the request starts, so a chat reported again while it
                // is in flight is either recent (skipped) or queued anew, never folded into the batch already on its way.
                let messages = Array(sends.prefix(OwnSessions.batchLimit))
                sends.removeFirst(messages.count)
                // The chats of the messages are listed too: a plugin that does not read `sent` knows them from here.
                var listed = Set<String>()
                var batch = messages.filter { listed.insert($0).inserted }
                queued.removeAll { listed.contains($0) }
                let known = queued.prefix(OwnSessions.batchLimit - batch.count)
                queued.removeFirst(known.count)
                batch += known
                let at = now()
                for id in batch { sentAt[id] = at }
                do {
                    let accepted = try await service.reportOwnSessions(deviceID: deviceID, sessionIDs: batch, sent: messages)
                    guard accepted else {
                        isUnsupported = true
                        queued = []
                        sends = []
                        AppLog.notifications.notice("this server's plugin does not take chat reports: notices follow its own rules")
                        break
                    }
                    failures = 0
                } catch {
                    for id in batch where sentAt[id] == at { sentAt[id] = nil }
                    queued.insert(contentsOf: batch.filter { !queued.contains($0) }, at: 0)
                    sends.insert(contentsOf: messages, at: 0)
                    if Task.isCancelled { break }
                    failures += 1
                    AppLog.notifications.notice("chats not reported: \(String(describing: error), privacy: .private)")
                    let pause = min(1 << min(failures, 6), Self.maxPause)
                    do { try await sleep(.seconds(pause)) } catch { break }
                }
            }
            self?.task = nil
        }
    }
}
