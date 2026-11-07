import SwiftUI
import UIKit

/// The extension's principal class: hosts the SwiftUI sheet and gives it the two things only a view controller can do,
/// closing the request and opening the containing app.
final class ShareViewController: UIViewController {
    private var model: ShareModel?

    override func viewDidLoad() {
        super.viewDidLoad()
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let model = ShareModel(items: items, host: host)
        self.model = model

        let hosting = UIHostingController(rootView: ShareSheetView(model: model))
        addChild(hosting)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        hosting.didMove(toParent: self)
        model.start()
    }

    private var host: ShareModel.Host {
        ShareModel.Host(
            complete: { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil, completionHandler: nil) },
            cancel: { [weak self] in
                self?.extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
            },
            openApp: { [weak self] url in await self?.openContainingApp(url) ?? false }
        )
    }

    // MARK: Opening the app

    /// `NSExtensionContext.open` is honored for some extension kinds only (a share extension usually gets `false`); the
    /// window scene's `open(_:options:completionHandler:)` is the public call that works from here. Neither is
    /// guaranteed, so the caller keeps the share saved for the next time Hermes opens.
    private func openContainingApp(_ url: URL) async -> Bool {
        if let context = extensionContext {
            let opened = await withCheckedContinuation { continuation in
                context.open(url) { continuation.resume(returning: $0) }
            }
            if opened { return true }
        }
        guard let scene = view.window?.windowScene else { return false }
        return await withCheckedContinuation { continuation in
            scene.open(url, options: nil) { continuation.resume(returning: $0) }
        }
    }
}
