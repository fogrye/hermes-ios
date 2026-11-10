import Foundation
import HermesMarkdown
import SwiftUI
#if canImport(UIKit)
import UIKit
import WebKit
#endif

/// Draws LaTeX with the KaTeX bundled in this package, once per formula.
///
/// A formula is laid out by KaTeX in one hidden `WKWebView` (no network: the page, the script and the fonts are
/// package resources), snapshotted as a template image (alpha only, so one picture serves light and dark mode and any
/// text color) and remembered: in memory, and on disk with its box (`MathStore`). Views ask in this order:
/// 1. `metrics(for:)`: the box, synchronously, when the formula was ever drawn on this device: a row reserves its
///    exact size in the first frame;
/// 2. `image(for:)`: the picture, synchronously, when it is in memory;
/// 3. `ensure(_:)`: draws or loads it (serialised, de-duplicated) and returns when `image(for:)` has it.
///
/// The web view and its process live only while formulas are being drawn (about 20 s of idleness).
@MainActor
final class MathRenderer {
    static let shared = MathRenderer()

    /// KaTeX is laid out at this font size (CSS px); a view scales the picture to the text around it.
    nonisolated static let referenceFontSize: CGFloat = 20
    /// Device pixels per CSS px of the stored picture.
    nonisolated static let pixelRatio: CGFloat = 3
    /// A formula that takes longer than this is given up (and the web view recreated): pathological input.
    nonisolated static let renderTimeout: Duration = .seconds(6)

    private let store: MathStore
    private var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var queue: [(key: String, span: MathSpan)] = []
    private var worker: Task<Void, Never>?
    private var failed: Set<String> = []
    private var enqueued: Set<String> = []

    #if canImport(UIKit)
    private let images: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 600
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()
    private var web: WKWebView?
    private var loader: MathPageLoader?
    private var idleTask: Task<Void, Never>?
    #endif

    init(store: MathStore = MathStore()) {
        self.store = store
    }

    // MARK: Synchronous lookups

    func metrics(for span: MathSpan) -> MathMetrics? {
        store.metrics(forKey: span.cacheKey)
    }

    /// Whether drawing this formula already failed (KaTeX timed out or the snapshot was empty).
    func hasFailed(_ span: MathSpan) -> Bool { failed.contains(span.cacheKey) }

    // MARK: Requests

    /// Starts drawing the formulas that are neither in memory nor on disk. Cheap to call repeatedly.
    func prewarm(_ spans: [MathSpan]) {
        for span in spans {
            let key = span.cacheKey
            guard store.metrics(forKey: key) == nil, !failed.contains(key), !enqueued.contains(key) else { continue }
            enqueue(key, span)
        }
    }

    /// Returns when the formula's picture is in memory (drawn or loaded from disk), or drawing it failed.
    func ensure(_ span: MathSpan) async {
        let key = span.cacheKey
        #if canImport(UIKit)
        if images.object(forKey: key as NSString) != nil { return }
        if store.metrics(forKey: key) != nil {
            store.touch(key)
            if await loadFromDisk(key: key, metrics: store.metrics(forKey: key)) { return }
        }
        #endif
        if failed.contains(key) { return }
        await withCheckedContinuation { continuation in
            waiting[key, default: []].append(continuation)
            if !enqueued.contains(key) { enqueue(key, span) }
        }
    }

    private func enqueue(_ key: String, _ span: MathSpan) {
        enqueued.insert(key)
        queue.append((key, span))
        startWorkerIfNeeded()
    }

    private func finish(_ key: String) {
        enqueued.remove(key)
        let continuations = waiting.removeValue(forKey: key) ?? []
        for continuation in continuations { continuation.resume() }
    }

    private func startWorkerIfNeeded() {
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while let self, let job = self.queue.first {
                self.queue.removeFirst()
                await self.draw(job.key, job.span)
                self.finish(job.key)
            }
            self?.worker = nil
            self?.scheduleTeardown()
        }
    }

    #if canImport(UIKit)

    // MARK: Pictures

    /// The picture at the scale of `fontSize` text, ready for `Image` (template, so the text color tints it).
    func image(for span: MathSpan, fontSize: CGFloat) -> Image? {
        guard let source = images.object(forKey: span.cacheKey as NSString), let cg = source.cgImage,
              let metrics = store.metrics(forKey: span.cacheKey) else { return nil }
        let factor = fontSize / Self.referenceFontSize
        // The point size of an image is its pixels over its scale: choose the scale that yields `width × factor`.
        let scale = CGFloat(cg.width) / (metrics.width * factor)
        let scaled = UIImage(cgImage: cg, scale: scale, orientation: .up).withRenderingMode(.alwaysTemplate)
        return Image(uiImage: scaled)
    }

    /// A transparent picture of exactly the formula's box (to keep a line's layout while the real picture loads).
    func blankImage(metrics: MathMetrics, fontSize: CGFloat) -> Image {
        let factor = fontSize / Self.referenceFontSize
        let size = CGSize(width: metrics.width * factor, height: metrics.height * factor)
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = false
        let blank = UIGraphicsImageRenderer(size: size, format: format).image { _ in }
        return Image(uiImage: blank)
    }

    private func loadFromDisk(key: String, metrics: MathMetrics?) async -> Bool {
        guard metrics != nil else { return false }
        let url = store.imageURL(forKey: key)
        let loaded: UIImage? = await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else { return nil }
            return image.preparingForDisplay() ?? image
        }.value
        guard let loaded else { return false }
        images.setObject(loaded, forKey: key as NSString, cost: loaded.cgImage.map { $0.bytesPerRow * $0.height } ?? 1)
        return true
    }

    // MARK: Drawing

    private func draw(_ key: String, _ span: MathSpan) async {
        if images.object(forKey: key as NSString) != nil { return }
        if let metrics = store.metrics(forKey: key), await loadFromDisk(key: key, metrics: metrics) { return }
        idleTask?.cancel()
        switch await drawWithTimeout(span) {
        case .drawn(let result):
            images.setObject(
                result.image, forKey: key as NSString, cost: result.image.cgImage.map { $0.bytesPerRow * $0.height } ?? 1
            )
            store.save(key: key, metrics: result.metrics, png: result.png)
        case .failed:
            failed.insert(key)
        case .unavailable:
            // No window yet, or the page did not load: a later request tries again.
            resetWebView()
        }
    }

    private struct DrawResult {
        var image: UIImage
        var metrics: MathMetrics
        var png: Data
    }

    private enum Outcome {
        case drawn(DrawResult)
        case failed
        case unavailable
    }

    /// `drawOnce`, given up after `renderTimeout` (the web view is then thrown away with whatever it is stuck on). A formula
    /// that ran out of time on a page that had not finished loading (a slow first load of KaTeX) is not the formula's fault:
    /// it is `unavailable`, so a later request tries it again, and only one that was being laid out is `failed`.
    private func drawWithTimeout(_ span: MathSpan) async -> Outcome {
        await withCheckedContinuation { continuation in
            var resumed = false
            func finish(_ outcome: Outcome) {
                guard !resumed else { return }
                resumed = true
                continuation.resume(returning: outcome)
            }
            let work = Task { @MainActor in finish(await self.drawOnce(span)) }
            Task { @MainActor in
                try? await Task.sleep(for: Self.renderTimeout)
                guard !resumed else { return }
                let pageLoaded = self.loader?.isLoaded ?? false
                work.cancel()
                self.resetWebView()
                finish(pageLoaded ? .failed : .unavailable)
            }
        }
    }

    private func drawOnce(_ span: MathSpan) async -> Outcome {
        guard let web = await readyWebView() else { return .unavailable }
        // The page lays the formula out at `scale` times its size, so WebKit rasterises text and rules at that size:
        // a snapshot only resamples, it never adds resolution.
        let scale = Self.pixelRatio
        let raw: Any?
        do {
            raw = try await web.callAsyncJavaScript(
                "return await renderMath(source, display, scale)",
                arguments: ["source": span.source, "display": span.display, "scale": scale],
                in: nil, contentWorld: .page
            )
        } catch {
            return .failed
        }
        // Everything the page reports is in device-sized (scaled) pixels.
        guard let box = raw as? [String: Any], let x = box["x"] as? Double, let y = box["y"] as? Double,
              let w = box["w"] as? Double, let h = box["h"] as? Double, let b = box["b"] as? Double,
              w > 0, h > 0, w.isFinite, h.isFinite else { return .failed }
        // A little air around the ink box (italic overhang, radical tips); it also separates the formula from the text.
        let pad = 3.0 * scale
        let left = max(0, x - pad).rounded(.down)
        let top = max(0, y - pad).rounded(.down)
        let width = Int((x + w + pad - left).rounded(.up))
        let height = Int((y + h + pad - top).rounded(.up))
        guard width < 12000, height < 6000 else { return .failed }
        // A snapshot has no alpha: the page is black on white and the picture is its ink as coverage, cropped to the ink
        // so that the box a row reserves (and the line it sits in) is as tight as the formula itself.
        guard let cg = await snapshot(web, left: left, top: top, width: width, height: height, scale: scale),
              let ink = Self.inkMask(from: cg) else { return .failed }
        let metrics = MathMetrics(
            width: Double(ink.image.width) / scale,
            height: Double(ink.image.height) / scale,
            baseline: (y + b - top - Double(ink.cropTop)) / scale
        )
        let image = UIImage(cgImage: ink.image, scale: CGFloat(ink.image.width) / metrics.width, orientation: .up)
        guard let png = image.pngData() else { return .failed }
        return .drawn(DrawResult(image: image, metrics: metrics, png: png))
    }

    /// The box at (`left`, `top`) of the page, `width × height` laid-out pixels, as one picture with a pixel for each. WebKit
    /// only paints what is inside the app's window, so a box larger than the window is taken in pieces (`MathTiling`): the
    /// page's stage is moved under a view that fits the window, once per piece.
    private func snapshot(
        _ web: WKWebView, left: Double, top: Double, width: Int, height: Int, scale: Double
    ) async -> CGImage? {
        let limit = web.window?.bounds.size ?? CGSize(width: 320, height: 480)
        let tiles = MathTiling.tiles(width: width, height: height, maxWidth: Int(limit.width), maxHeight: Int(limit.height))
        var pieces: [(tile: MathTiling.Tile, image: CGImage)] = []
        for tile in tiles {
            do {
                _ = try await web.callAsyncJavaScript(
                    "placeStage(dx, dy, scale)",
                    arguments: ["dx": left + Double(tile.x), "dy": top + Double(tile.y), "scale": scale],
                    in: nil, contentWorld: .page
                )
            } catch {
                return nil
            }
            web.frame = CGRect(x: 0, y: 0, width: tile.width, height: tile.height)
            _ = try? await web.evaluateJavaScript("0")
            // `snapshotWidth` is in points and the image comes out at the screen's scale: ask for as many points as give
            // one pixel per laid-out pixel.
            let configuration = WKSnapshotConfiguration()
            configuration.rect = CGRect(x: 0, y: 0, width: tile.width, height: tile.height)
            configuration.snapshotWidth = NSNumber(value: Double(tile.width) / web.traitCollection.displayScale)
            guard let snapshot = try? await web.takeSnapshot(configuration: configuration),
                  let cg = snapshot.cgImage, cg.width > 0 else { return nil }
            pieces.append((tile, cg))
        }
        return MathTiling.stitch(pieces, width: width, height: height)
    }

    /// Black ink on white as an image that is black where the ink is, with the ink's coverage as alpha (template images
    /// take their color from the text around them, so only the coverage matters), cropped to the ink plus a small margin
    /// (`cropTop` is how many pixel rows were cut off the top).
    nonisolated static func inkMask(from image: CGImage) -> (image: CGImage, cropTop: Int)? {
        let width = image.width
        let height = image.height
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 255, count: bytesPerRow * height)
        let bitmap = CGImageAlphaInfo.premultipliedLast.rawValue
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmap
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var minX = width, maxX = -1, minY = height, maxY = -1
        for y in 0..<height {
            for x in 0..<width {
                let index = y * bytesPerRow + x * 4
                // "White" is not exactly 255 after color management: a floor keeps the box clear; KaTeX's strokes are
                // light next to the system font, so the coverage gets a small boost.
                let ink = 255 - Int(pixels[index + 1])
                let coverage = UInt8(ink <= 10 ? 0 : min(255, (ink - 10) * 6 / 5))
                pixels[index] = 0
                pixels[index + 1] = 0
                pixels[index + 2] = 0
                pixels[index + 3] = coverage
                if coverage > 24 {
                    minX = min(minX, x)
                    maxX = max(maxX, x)
                    minY = min(minY, y)
                    maxY = max(maxY, y)
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let full = CGImage(
                  width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: bitmap), provider: provider,
                  decode: nil, shouldInterpolate: true, intent: .defaultIntent
              ) else { return nil }
        guard maxX >= minX, maxY >= minY else { return (full, 0) }
        // Air on the sides separates the formula from the words next to it; above and below only the antialiasing.
        let marginX = 5
        let marginY = 2
        let crop = CGRect(
            x: max(0, minX - marginX), y: max(0, minY - marginY),
            width: min(width, maxX + marginX + 1) - max(0, minX - marginX),
            height: min(height, maxY + marginY + 1) - max(0, minY - marginY)
        )
        guard let cropped = full.cropping(to: crop) else { return (full, 0) }
        return (cropped, Int(crop.minY))
    }

    // MARK: Web view

    private func readyWebView() async -> WKWebView? {
        if let web, let loader, loader.isLoaded { return web }
        if web == nil {
            guard let window = Self.hostWindow(), let page = Self.pageURL else { return nil }
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 120), configuration: configuration)
            view.isOpaque = true
            view.backgroundColor = .white
            view.scrollView.backgroundColor = .white
            // The window's safe area would push the page down and every snapshot rect with it.
            view.scrollView.contentInsetAdjustmentBehavior = .never
            view.scrollView.isScrollEnabled = false
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
            view.accessibilityElementsHidden = true
            // Not hidden and not faded: WebKit stops painting a hidden view, and a snapshot carries the view's alpha.
            // It sits under the app's own (opaque) content, so it is never seen.
            view.alpha = 1
            let loader = MathPageLoader()
            view.navigationDelegate = loader
            window.insertSubview(view, at: 0)
            view.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
            web = view
            self.loader = loader
        }
        guard let loader else { return nil }
        await loader.waitUntilLoaded()
        return loader.isLoaded ? web : nil
    }

    private func resetWebView() {
        loader?.cancel()
        web?.removeFromSuperview()
        web = nil
        loader = nil
    }

    private func scheduleTeardown() {
        idleTask?.cancel()
        idleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, let self, self.worker == nil, self.queue.isEmpty else { return }
            self.resetWebView()
        }
    }

    static let pageURL: URL? = Bundle.module.url(forResource: "KaTeX", withExtension: nil)?.appending(path: "render.html")

    private static func hostWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? windows.first
    }

    #else

    private func draw(_ key: String, _ span: MathSpan) async {
        failed.insert(key)
    }

    private func scheduleTeardown() {}

    func image(for span: MathSpan, fontSize: CGFloat) -> Image? { nil }

    func blankImage(metrics: MathMetrics, fontSize: CGFloat) -> Image { Image(systemName: "function") }

    #endif
}

#if canImport(UIKit)
/// Tells when the formula page has loaded (or that it failed), and keeps the web view on that page.
@MainActor
private final class MathPageLoader: NSObject, WKNavigationDelegate {
    private(set) var isLoaded = false
    private var failed = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func waitUntilLoaded() async {
        if isLoaded || failed { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    /// Gives up on the page: whoever waits for it is resumed (and finds it not loaded). Called when the web view is
    /// dropped, so no task is left suspended on a page that will never report.
    func cancel() { settle(loaded: false) }

    private func settle(loaded: Bool) {
        isLoaded = loaded
        failed = !loaded
        let pending = waiters
        waiters = []
        for waiter in pending { waiter.resume() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { settle(loaded: true) }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { settle(loaded: false) }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: any Error
    ) { settle(loaded: false) }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { settle(loaded: false) }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        // Only the bundled page itself; a formula can never navigate anywhere.
        decisionHandler(navigationAction.request.url?.isFileURL == true ? .allow : .cancel)
    }
}
#endif
