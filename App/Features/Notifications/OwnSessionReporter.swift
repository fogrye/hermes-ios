import Foundation
import HermesCore

/// Tells the server's plugin which chats this phone started or wrote into, so that notifications and Live Activities that the
/// plugin starts remotely are for these chats only (`fogrye/hermes-live-activity` README "Own chats only"). Desktop, the TUI
/// and this app reach Hermes through the same gateway, so the server cannot tell their sessions apart: only the phone knows
/// which chats it sent from.
///
/// **What counts.** Every message that leaves this phone into a chat (typed, spoken, queued, retried, regenerated, steered)
/// and every chat it creates or branches: `ChatViewModel` reports the stored session id before the message goes out.
///
/// **How it is sent.** One report is idempotent and cheap. Reports made while one is in flight go out together in the next
/// request (at most `OwnSessions.batchLimit` ids each); a chat reported again within `renewAfter` is not sent again. A failed
/// request is tried again with growing pauses. A plugin that answers "no such route" (older, or not enabled for the profile) is
/// left alone for the rest of the session. The newest `remembered` ids are kept on this device per server and sent again
/// whenever the notification registration is made anew, so a server that lost its list (or a re-registration) misses
/// only the chats written before this version.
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
            while let self, !queued.isEmpty, !isStopped {
                // The batch leaves the queue and counts as sent when the request starts, so a chat reported again while it
                // is in flight is either recent (skipped) or queued anew, never folded into the batch already on its way.
                let batch = Array(queued.prefix(OwnSessions.batchLimit))
                queued.removeFirst(batch.count)
                let at = now()
                for id in batch { sentAt[id] = at }
                do {
                    let accepted = try await service.reportOwnSessions(deviceID: deviceID, sessionIDs: batch)
                    guard accepted else {
                        isUnsupported = true
                        queued = []
                        AppLog.notifications.notice("this server's plugin does not take chat reports: notices follow its own rules")
                        break
                    }
                    failures = 0
                } catch {
                    for id in batch where sentAt[id] == at { sentAt[id] = nil }
                    queued.insert(contentsOf: batch.filter { !queued.contains($0) }, at: 0)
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
