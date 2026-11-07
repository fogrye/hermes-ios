import SafariServices
import SwiftUI

/// Where a tapped web link opens: in a Safari view inside the app (the default) or in Safari itself. One setting
/// (Settings → Links) for every link of the app: replies, your own messages, settings and sheets all go through the
/// environment's `openURL`.
nonisolated enum LinkOpening {
    static let storageKey = "hermes.links.openInApp"

    static func opensInApp(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: storageKey) as? Bool ?? true
    }

    /// Only web addresses can go in a Safari view (it refuses anything else).
    static func canOpenInApp(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return (scheme == "http" || scheme == "https") && url.host() != nil
    }

    /// Whether a link is handled in the app (`true`) or handed to the system (`false`).
    static func shouldOpenInApp(_ url: URL, opensInApp: Bool) -> Bool {
        opensInApp && canOpenInApp(url)
    }
}

private struct LinkOpeningModifier: ViewModifier {
    func body(content: Content) -> some View {
        content.environment(\.openURL, OpenURLAction { url in
            guard LinkOpening.shouldOpenInApp(url, opensInApp: LinkOpening.opensInApp()) else { return .systemAction }
            return InAppBrowser.present(url) ? .handled : .systemAction
        })
    }
}

extension View {
    /// Routes the links of this view tree through the in-app browser setting.
    func hermesLinkOpening() -> some View { modifier(LinkOpeningModifier()) }
}

/// Presents a `SFSafariViewController` over whatever is on screen (a sheet, a full-screen cover or the root), which a
/// SwiftUI sheet from the root view could not do while another presentation is up.
@MainActor
enum InAppBrowser {
    @discardableResult
    static func present(_ url: URL) -> Bool {
        guard let top = topViewController() else { return false }
        let controller = SFSafariViewController(url: url)
        controller.dismissButtonStyle = .done
        top.present(controller, animated: true)
        return true
    }

    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        var top = scene?.windows.first(where: \.isKeyWindow)?.rootViewController ?? scene?.windows.first?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }
}

/// Settings → Links: open web links in the app or in Safari.
struct LinkOpeningSettingsSection: View {
    @AppStorage(LinkOpening.storageKey) private var opensInApp = true

    var body: some View {
        Section {
            Picker("Open links in", selection: $opensInApp) {
                Text("Hermes").tag(true)
                Text("Safari").tag(false)
            }
            .accessibilityIdentifier("settings.linksOpenIn")
        } header: {
            Text("Links")
        } footer: {
            Text("Hermes shows a page in a Safari view without leaving the app. Long-press a link for Open in Safari.")
        }
    }
}
