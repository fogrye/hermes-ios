import CryptoKit
import Foundation

/// What a preview's web view does with a navigation it is asked about.
public enum HTMLNavigationDecision: Equatable, Sendable {
    /// Let it load (the page itself, or a frame inside the page).
    case allow
    /// Drop it: nothing moves the preview away from its page.
    case cancel
    /// Not in the preview: hand the link to the app (in-app browser, Safari, Mail).
    case open(URL)
}

public extension HTMLSandbox {
    /// The decision for one navigation request of a preview.
    ///
    /// - The top-level page is only ever the one the loader asked for (`isOurLoad`). A link the reader tapped (also
    ///   one that asks for a new window) opens outside the preview; a script's redirect, `meta refresh`, form post or
    ///   `window.open` goes nowhere.
    /// - A link opens only while `isTouched`: the page is one the reader can touch (not the picture of a page in a
    ///   reply) and a finger was on it a moment ago (`HTMLTouchGate`). A script's `a.click()` is reported as a link
    ///   activation like a tap, so without this a page could open any address by itself, sending out what it knows
    ///   while its network is off.
    /// - Frames load only with network access (they are blocked by the page's policy anyway); a frame may navigate
    ///   itself, the way a player or a map does.
    static func navigation(
        url: URL?, isMainFrame: Bool, isOurLoad: Bool, isLinkClick: Bool, isTouched: Bool, allowNetwork: Bool
    ) -> HTMLNavigationDecision {
        let scheme = url?.scheme?.lowercased()
        if isMainFrame {
            if isOurLoad { return .allow }
            guard isLinkClick, isTouched, let url, let scheme, openableSchemes.contains(scheme) else { return .cancel }
            return .open(url)
        }
        guard let scheme else { return .cancel }
        if scheme == "about" { return .allow }
        guard allowNetwork else { return .cancel }
        return frameSchemes.contains(scheme) ? .allow : .cancel
    }

    private static let openableSchemes: Set<String> = ["http", "https", "mailto", "tel"]
    private static let frameSchemes: Set<String> = ["http", "https", "blob", "data"]
}

/// When a finger last touched a page, so a link opens only as the answer to a touch. The web view records every touch
/// (`CanvasWKWebView`); a navigation asks `isRecent`.
public struct HTMLTouchGate: Sendable {
    /// How long after a touch (its start, a move, its end) a link activation still counts as the reader's.
    public static let window: Duration = .seconds(1)

    private var last: ContinuousClock.Instant?
    private let window: Duration

    /// `window`: how long a touch counts; only a test on a loaded machine, where WebKit answers a click seconds after it,
    /// asks for another than `HTMLTouchGate.window`.
    public init(window: Duration = Self.window) { self.window = window }

    public mutating func touched(at now: ContinuousClock.Instant = .now) { last = now }

    public func isRecent(at now: ContinuousClock.Instant = .now) -> Bool {
        guard let last else { return false }
        return last <= now && now - last <= window
    }
}

/// The network choice made for each page, kept on the device so a page that is scrolled away, reloaded, opened full screen,
/// opened from the Artifacts list or opened again later still comes up as the reader left it. There is one key per page
/// wherever it is shown (`pageKey`: its kind and its text, white space at the ends and line ending style aside); the most
/// recent choices are kept, the oldest forgotten.
public struct HTMLNetworkChoices {
    /// UserDefaults key of the app setting "HTML previews: Allow network by default" (off unless set).
    public static let defaultKey = "hermes.htmlPreview.allowNetworkByDefault"
    static let storageKey = "hermes.htmlPreview.networkChoices"
    /// How many pages' choices are kept.
    public static let capacity = 200

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Whether previews of pages with no choice of their own may use the network: the app setting.
    public var allowsByDefault: Bool { defaults.bool(forKey: Self.defaultKey) }

    /// The reader's explicit choice for this page, `nil` when there is none.
    public func choice(forPage key: String) -> Bool? {
        let prefix = key + "="
        guard let entry = entries.last(where: { $0.hasPrefix(prefix) }) else { return nil }
        return entry.hasSuffix("=1")
    }

    /// Every kept choice by page key (the latest for a key wins), read once so a caller can answer from memory.
    public func all() -> [String: Bool] {
        var result: [String: Bool] = [:]
        for entry in entries {
            guard let separator = entry.firstIndex(of: "=") else { continue }
            result[String(entry[..<separator])] = entry.hasSuffix("=1")
        }
        return result
    }

    /// Whether this page may use the network: its own choice, else the app setting. The one answer every place that shows
    /// the page (inline, full screen, the Artifacts list, its versions) gives.
    public func allows(page key: String) -> Bool { choice(forPage: key) ?? allowsByDefault }

    public func record(_ allowed: Bool, forPage key: String) {
        var list = entries.filter { !$0.hasPrefix(key + "=") }
        list.append("\(key)=\(allowed ? 1 : 0)")
        if list.count > Self.capacity { list.removeFirst(list.count - Self.capacity) }
        defaults.set(list, forKey: Self.storageKey)
    }

    /// A stable fingerprint of a page (its kind and text): the same page gets the same key on every launch and in every
    /// place that shows it. The text is compared without the white space at its ends and with `\n` line endings, so the
    /// block of a reply, the text a tool wrote and a file read back from the host agree.
    public static func pageKey(kind: HTMLSandbox.Kind, source: String) -> String {
        var input = Data(kind.rawValue.utf8)
        input.append(0)
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        input.append(contentsOf: (text.utf8.contains(13) ? text.replacingOccurrences(of: "\r\n", with: "\n") : text).utf8)
        return SHA256.hash(data: input).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private var entries: [String] { defaults.stringArray(forKey: Self.storageKey) ?? [] }
}
