import HermesCore
import Observation
import SwiftUI

/// The last message of every chat whose transcript the app has fetched (opened chats and the background prefill of
/// `TranscriptCache`), as chat rows quote it. Filled when a transcript is stored, so a row never parses anything; it
/// outlives the cache's LRU eviction (a row must not lose its preview because other chats were opened) and is pruned to
/// the chats the list shows.
@MainActor
@Observable
final class ChatPreviewStore {
    private(set) var previews: [SessionKey: ChatPreview] = [:] {
        didSet { didChange?() }
    }
    /// Called after every change (the cache persists the previews).
    @ObservationIgnored var didChange: (() -> Void)?

    func preview(for key: SessionKey) -> ChatPreview? { previews[key] }

    func set(_ preview: ChatPreview?, for key: SessionKey) {
        guard previews[key] != preview else { return }
        previews[key] = preview
    }

    /// A preview read back from disk: no change notification, it is already on disk.
    func seed(_ preview: ChatPreview, for key: SessionKey) {
        previews.updateValue(preview, forKey: key)
    }

    /// The chat list was fetched: previews of chats it no longer holds go, and so do those of `stale` chats (their
    /// transcript changed and will not be fetched again soon). A refetched chat's preview stays until its new one lands.
    func reconcile(listed: [SessionSummary], dropping stale: Set<SessionKey>) {
        let keys = Set(listed.map(\.key))
        let kept = previews.filter { keys.contains($0.key) && !stale.contains($0.key) }
        if kept.count != previews.count { previews = kept }
    }

    func remove(profile: String) {
        let doomed = previews.keys.filter { $0.profile == (ProfileScope.normalized(profile) ?? "") }
        guard !doomed.isEmpty else { return }
        previews = previews.filter { !doomed.contains($0.key) }
    }

    func removeAll() {
        if !previews.isEmpty { previews = [:] }
    }
}

extension EnvironmentValues {
    @Entry var chatPreviews: ChatPreviewStore?
}
