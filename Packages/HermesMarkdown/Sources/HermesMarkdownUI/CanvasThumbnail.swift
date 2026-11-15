#if canImport(UIKit)
import HermesMarkdown
import SwiftUI
import UIKit
import WebKit

/// A small picture of a page for lists (the Artifacts list of canvases): the page is loaded once in a web view that is not on
/// screen, under the same rules as everywhere (its own network choice included), photographed after it settled, and the
/// picture is kept in memory and in the caches folder. One page is rendered at a time and only for rows that are on screen.
@MainActor
final class CanvasSnapshots {
    static let shared = CanvasSnapshots()

    /// The page is laid out this big and photographed down to `width`.
    static let layoutSize = CGSize(width: 390, height: 500)
    static let width: CGFloat = 200
    /// How long a page may take to load, and how long it is given to draw after it has.
    static let loadTimeout: Duration = .seconds(6)
    static let settle: Duration = .milliseconds(700)
    static let diskLimit = 300

    private let memory = NSCache<NSString, UIImage>()
    /// The render of one page and how many views wait for it.
    @MainActor private final class Job {
        let task: Task<UIImage?, Never>
        var waiters = 1
        init(_ task: Task<UIImage?, Never>) { self.task = task }
    }

    private var inFlight: [String: Job] = [:]
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private let folder: URL

    init(folder: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("CanvasThumbnails", isDirectory: true)) {
        self.folder = folder
        memory.countLimit = 40
    }

    /// Part of every cache key (memory and disk): raised whenever the page's document, its policy or the picture's layout
    /// change, so pictures made by an older build are not kept.
    static let version = 5

    private func cacheKey(_ key: String, network: Bool) -> String { "v\(Self.version)-\(key)-\(network ? "n" : "o")" }

    /// The picture if it is in memory: available in a view's first frame.
    func cached(key: String, network: Bool) -> UIImage? { memory.object(forKey: cacheKey(key, network: network) as NSString) }

    /// The picture of the page: from memory, from disk, else rendered.
    func image(source: String, kind: HTMLSandbox.Kind, key: String, network: Bool) async -> UIImage? {
        let name = cacheKey(key, network: network)
        if let image = memory.object(forKey: name as NSString) { return image }
        let job: Job
        if let running = inFlight[name] {
            running.waiters += 1
            job = running
        } else {
            let folder = folder
            let task = Task { [weak self] () -> UIImage? in
                if let data = await Task.detached(priority: .utility, operation: { try? Data(contentsOf: folder.appendingPathComponent("\(name).jpg")) }).value,
                   let image = UIImage(data: data) {
                    self?.memory.setObject(image, forKey: name as NSString)
                    return image
                }
                guard let self, let image = await self.render(source: source, kind: kind, network: network) else { return nil }
                memory.setObject(image, forKey: name as NSString)
                if let data = image.jpegData(compressionQuality: 0.75) {
                    let limit = Self.diskLimit
                    Task.detached(priority: .utility) { Self.store(data, as: name, in: folder, limit: limit) }
                }
                return image
            }
            job = Job(task)
            inFlight[name] = job
        }
        // The render is one task shared by everyone who asked for the page; it stops when the last of them goes (the
        // Artifacts sheet closed, the row scrolled away), instead of rendering on for views that no longer exist.
        let image = await withTaskCancellationHandler {
            await job.task.value
        } onCancel: {
            Task { @MainActor in self.leave(job, name: name) }
        }
        if inFlight[name] === job { inFlight[name] = nil }
        return image
    }

    /// One of the waiters of `job` is gone; the last to go stops the render.
    private func leave(_ job: Job, name: String) {
        job.waiters -= 1
        guard job.waiters <= 0 else { return }
        job.task.cancel()
        if inFlight[name] === job { inFlight[name] = nil }
    }

    nonisolated private static func store(_ data: Data, as name: String, in folder: URL, limit: Int) {
        let manager = FileManager.default
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: folder.appendingPathComponent("\(name).jpg"), options: .atomic)
        let files = (try? manager.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles
        )) ?? []
        guard files.count > limit else { return }
        let dated = files.map {
            ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
        }
        for (url, _) in dated.sorted(by: { $0.1 < $1.1 }).prefix(files.count - limit) { try? manager.removeItem(at: url) }
    }

    // MARK: Rendering

    private func acquire() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func release() {
        if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
    }

    private func render(source: String, kind: HTMLSandbox.Kind, network: Bool) async -> UIImage? {
        await acquire()
        defer { release() }
        // Cancelled while it waited its turn (its view went): the queue moves on without a web view being made.
        guard !Task.isCancelled, let window = Self.window else { return nil }
        let controller = CanvasWebController()
        let web = controller.web
        // Off screen but in a window, so the page lays out and draws.
        // Below the window's top safe area: a web view that overlaps it gets that inset as page padding (about 59 pt under the
        // Dynamic Island), which put the page 30 pt down in the card.
        web.frame = CGRect(origin: CGPoint(x: -10_000, y: window.safeAreaInsets.top), size: Self.layoutSize)
        web.isUserInteractionEnabled = false
        // The web view is clear (a page paints its own background), and a clear snapshot turns black in the JPEG kept on
        // disk: photograph the page on white.
        web.isOpaque = true
        web.backgroundColor = .white
        web.scrollView.backgroundColor = .white
        window.addSubview(web)
        defer {
            web.removeFromSuperview()
            controller.tearDown()
        }
        await withTaskGroup(of: Void.self) { group in
            let finished = AsyncStream<Void>.makeStream()
            controller.onFinished = { finished.continuation.yield() }
            controller.load(html: HTMLSandbox.document(source: source, kind: kind), allowsNetwork: network)
            group.addTask { for await _ in finished.stream { return } }
            group.addTask { try? await Task.sleep(for: Self.loadTimeout) }
            await group.next()
            group.cancelAll()
        }
        try? await Task.sleep(for: Self.settle)
        guard !Task.isCancelled else { return nil }
        let configuration = WKSnapshotConfiguration()
        configuration.snapshotWidth = NSNumber(value: Double(Self.width))
        return try? await web.takeSnapshot(configuration: configuration)
    }

    private static var window: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first
    }
}

/// A page as a small picture: the box is there in the first frame (a white page with its glyph), and the picture replaces it
/// in place, from memory at once when it was seen before.
public struct CanvasThumbnail: View {
    private let source: String
    private let kind: HTMLSandbox.Kind
    private let key: String
    /// The chat's thumbnail has its own rounded corners and hairline; a card that scales it up clips the page itself.
    private let framed: Bool
    @State private var image: UIImage?

    public static let size = CGSize(width: 52, height: 66)

    public init(source: String, kind: HTMLSandbox.Kind, framed: Bool = true) {
        self.framed = framed
        self.source = source
        self.kind = kind
        let key = HTMLNetworkChoices.pageKey(kind: kind, source: source)
        self.key = key
        _image = State(initialValue: CanvasSnapshots.shared.cached(key: key, network: CanvasNetworkState.shared.allows(key)))
    }

    public var body: some View {
        let network = CanvasNetworkState.shared.allows(key)
        ZStack {
            Color.white
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: Self.size.width, height: Self.size.height, alignment: .top)
                    .transition(.opacity)
            } else {
                Image(systemName: kind == .svg ? "scribble.variable" : "safari")
                    .font(.title3)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipShape(RoundedRectangle(cornerRadius: framed ? 8 : 0, style: .continuous))
        .overlay {
            if framed { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5) }
        }
        .task(id: "\(key)|\(network)") {
            let found = await CanvasSnapshots.shared.image(source: source, kind: kind, key: key, network: network)
            guard !Task.isCancelled, let found else { return }
            withAnimation(.easeOut(duration: 0.2)) { image = found }
        }
        .accessibilityHidden(true)
    }
}
#endif
