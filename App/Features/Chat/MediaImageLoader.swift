import HermesChat
import HermesCore
import ImageIO
import UIKit

/// Loads and caches attachment images for the transcript: the local preview first, otherwise `GET /api/media`.
/// Decoded images live in a cost-limited `NSCache`, so opening a few full-size photos never grows without bound.
@MainActor
final class MediaImageLoader {
    /// Decoded bytes the cache may hold before it starts evicting (about two full-screen photos plus thumbnails).
    nonisolated static let cacheByteLimit = 48 * 1024 * 1024

    let dashboard: any DashboardServicing
    /// The agent the chat runs under: the scope of the host files its replies show.
    let profile: String?
    /// What a reply's `MEDIA:` tags and `::preview` directives are drawn with; one instance, so the environment value never
    /// changes identity.
    private(set) lazy var mediaProvider = ChatMediaProvider(dashboard: dashboard, profile: profile)
    private let cache = NSCache<NSString, UIImage>()
    private var inflight: [String: Task<UIImage?, Never>] = [:]
    /// Aspect of every attachment seen so far (the decoded size, which keeps the original's proportions).
    private var sizes: [String: CGSize] = [:]

    init(dashboard: any DashboardServicing, profile: String? = nil) {
        self.dashboard = dashboard
        self.profile = profile
        cache.totalCostLimit = Self.cacheByteLimit
    }

    /// A downsampled image fit for `maxPixel` on its long edge; `nil` when the bytes cannot be loaded or decoded.
    func image(for attachment: MessageAttachment, maxPixel: CGFloat) async -> UIImage? {
        let key = Self.key(for: attachment, maxPixel: maxPixel)
        if let cached = cache.object(forKey: key as NSString) { return cached }
        if let task = inflight[key] { return await task.value }
        let dashboard = dashboard
        let task = Task { () -> UIImage? in
            let data: Data
            if let preview = attachment.localPreview {
                data = preview
            } else if let loaded = try? await dashboard.media(path: attachment.path) {
                data = loaded
            } else {
                return nil
            }
            return await Self.decode(data, maxPixel: maxPixel)
        }
        inflight[key] = task
        let image = await task.value
        inflight[key] = nil
        if let image {
            cache.setObject(image, forKey: key as NSString, cost: Self.cost(of: image))
            sizes[attachment.path] = image.size
        }
        return image
    }

    /// The cached image, if any (lets rows render without a placeholder flash when scrolled back).
    func cachedImage(for attachment: MessageAttachment, maxPixel: CGFloat) -> UIImage? {
        cache.object(forKey: Self.key(for: attachment, maxPixel: maxPixel) as NSString)
    }

    /// The picture's own bytes (not downsampled): what Copy, Save to Photos and Share hand on.
    func originalData(for attachment: MessageAttachment) async -> Data? {
        if let preview = attachment.localPreview { return preview }
        return try? await dashboard.media(path: attachment.path)
    }

    /// Width and height of the picture when it is known before it loads: from the local bytes of an image sent from
    /// this device (header only, no decoding), or from an earlier decode of the same attachment. Lets a row reserve
    /// the exact box for the thumbnail.
    func knownSize(of attachment: MessageAttachment) -> CGSize? {
        if let size = sizes[attachment.path] { return size }
        guard let data = attachment.localPreview, let size = Self.pixelSize(ofImageData: data) else { return nil }
        sizes[attachment.path] = size
        return size
    }

    nonisolated static func pixelSize(ofImageData data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat,
              width > 0, height > 0
        else { return nil }
        return CGSize(width: width, height: height)
    }

    nonisolated private static func key(for attachment: MessageAttachment, maxPixel: CGFloat) -> String {
        "\(attachment.path)|\(Int(maxPixel))"
    }

    /// Decoded size in bytes (RGBA).
    nonisolated static func cost(of image: UIImage) -> Int {
        Int(image.size.width * image.scale * image.size.height * image.scale) * 4
    }

    @concurrent private static func decode(_ data: Data, maxPixel: CGFloat) async -> UIImage? {
        guard let image = UIImage(data: data) else { return nil }
        let longEdge = max(image.size.width, image.size.height) * image.scale
        guard longEdge > maxPixel else { return await image.byPreparingForDisplay() ?? image }
        let ratio = maxPixel / longEdge
        let target = CGSize(width: image.size.width * image.scale * ratio, height: image.size.height * image.scale * ratio)
        return await image.byPreparingThumbnail(ofSize: target) ?? image
    }
}
