import HermesMarkdown
import Observation
import SwiftUI

/// The one source of truth for whether a page may use the network, for every place that shows it: the card in a reply, the
/// full-screen viewer, the Artifacts list and its thumbnails, every version of a canvas. A page is known by
/// `HTMLNetworkChoices.pageKey`; with no choice of its own it follows Settings → Chat → "HTML previews: Allow network by
/// default". A change made anywhere is seen everywhere at once.
@MainActor
@Observable
public final class CanvasNetworkState {
    public static let shared = CanvasNetworkState()

    @ObservationIgnored private let choices: HTMLNetworkChoices
    @ObservationIgnored private var defaultValue: Bool
    /// The reader's choices, read from the defaults once and kept here: asking is a dictionary lookup, never a decode of
    /// the stored list (a card asks on every redraw).
    @ObservationIgnored private var remembered: [String: Bool]
    /// Bumped by every change, so a view that asked for any page is redrawn when one changes.
    private var revision = 0

    public init(defaults: UserDefaults = .standard) {
        choices = HTMLNetworkChoices(defaults: defaults)
        defaultValue = choices.allowsByDefault
        remembered = choices.all()
        // The Settings switch writes the default straight to the defaults; follow it.
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.defaultsChanged() }
        }
    }

    /// Whether the page may use the network: its own choice, else the Settings default.
    public func allows(_ key: String) -> Bool {
        _ = revision
        return remembered[key] ?? defaultValue
    }

    /// Whether the reader made a choice for this page (as opposed to the default applying).
    public func hasChoice(_ key: String) -> Bool {
        _ = revision
        return remembered[key] != nil
    }

    public func set(_ allowed: Bool, for key: String) {
        choices.record(allowed, forPage: key)
        // The stored list forgets its oldest entries; so does this.
        remembered = choices.all()
        revision += 1
    }

    /// A binding to one page's state for a switch.
    public func binding(for key: String) -> Binding<Bool> {
        Binding(get: { self.allows(key) }, set: { self.set($0, for: key) })
    }

    private func defaultsChanged() {
        let value = choices.allowsByDefault
        guard value != defaultValue else { return }
        defaultValue = value
        revision += 1
    }
}
