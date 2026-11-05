import HermesChat
import HermesCore
import UIKit

/// Loads and caches attachment images for the transcript: the local preview first, otherwise `GET /api/media`.
@MainActor
final class MediaImageLoader {
    private let dashboard: any DashboardServicing
    private var cache: [String: UIImage] = [:]
    private var inflight: [String: Task<UIImage?, Never>] = [:]

    init(dashboard: any DashboardServicing) {
        self.dashboard = dashboard
    }

    /// A downsampled image fit for `maxPixel` on its long edge; `nil` when the bytes cannot be loaded or decoded.
    func image(for attachment: MessageAttachment, maxPixel: CGFloat) async -> UIImage? {
        let key = "\(attachment.path)|\(Int(maxPixel))"
        if let cached = cache[key] { return cached }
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
        if let image { cache[key] = image }
        return image
    }

    /// The cached thumbnail, if any (lets rows render without a placeholder flash when scrolled back).
    func cachedImage(for attachment: MessageAttachment, maxPixel: CGFloat) -> UIImage? {
        cache["\(attachment.path)|\(Int(maxPixel))"]
    }

    nonisolated private static func decode(_ data: Data, maxPixel: CGFloat) async -> UIImage? {
        guard let image = UIImage(data: data) else { return nil }
        let longEdge = max(image.size.width, image.size.height) * image.scale
        guard longEdge > maxPixel else { return await image.byPreparingForDisplay() ?? image }
        let ratio = maxPixel / longEdge
        let target = CGSize(width: image.size.width * image.scale * ratio, height: image.size.height * image.scale * ratio)
        return await image.byPreparingThumbnail(ofSize: target) ?? image
    }
}
