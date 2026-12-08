import HermesCore
import SwiftUI
import UIKit

/// A picture on an artifact page: the host's file, or the copy this device kept of one it just sent. The area is the page's
/// whole content from the first frame (a plain background the picture later sits on), holding a spinner and "Loading
/// picture…" while the bytes come, the picture (pinch to zoom, double tap) once they are there, and the reason with
/// Try Again when they cannot be had. Never a blank page.
struct ArtifactPictureView: View {
    enum Source {
        case host(FileEntry, FilesStore)
        case file(URL)
    }

    /// The longest edge, in pixels, the picture is decoded at (a photo's full size would cost more memory than it shows).
    nonisolated static let maxPixel: CGFloat = 4096

    /// When the host last changed the file; a later change than the one the picture was loaded for loads it again.
    let modified: Date?
    /// The file as the loading state names it.
    private let entry: FileEntry
    private let store: FilesStore?
    @State private var load: PictureLoad
    @State private var attempt = 0

    init(source: Source, modified: Date? = nil) {
        self.modified = modified
        switch source {
        case let .host(entry, store):
            self.entry = entry
            self.store = store
            // A picture shown before and unchanged on the host is on the page in the first frame.
            _load = State(initialValue: PictureLoad(cached: store.cachedPicture(for: entry)) {
                let picture = try await Self.fetch(source)
                store.cache(picture, for: entry)
                return picture
            })
        case let .file(url):
            entry = FileEntry(name: url.lastPathComponent, path: url.path, isDirectory: false)
            store = nil
            _load = State(initialValue: PictureLoad { try await Self.fetch(source) })
        }
    }

    var body: some View {
        ZStack {
            Theme.surface
            switch load.phase {
            case .loading:
                FileLoadingView(entry: entry, progress: store?.downloads[entry.path]?.progress)
                    .accessibilityIdentifier("artifacts.detail.picture.loading")
            case let .loaded(picture):
                PictureStage(picture: picture)
                    .id(ObjectIdentifier(picture))
                    .transition(.opacity)
            case let .failed(message):
                ContentUnavailableView {
                    Label("Can't Load Picture", systemImage: "photo")
                } description: {
                    Text("\(entry.name)\n\(message)")
                } actions: {
                    Button("Try Again") { attempt += 1 }
                        .accessibilityIdentifier("artifacts.detail.picture.retry")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.smooth(duration: 0.2), value: load.phase.image == nil)
        .task(id: attempt) { await load.run() }
        .onChange(of: modified) { old, new in
            guard old != nil, new != old else { return }
            load.invalidate()
            attempt += 1
        }
        .accessibilityIdentifier("artifacts.detail.picture")
    }

    private static func fetch(_ source: Source) async throws -> Picture {
        let data: Data
        switch source {
        case let .host(entry, store):
            data = try await store.pictureData(entry)
        case let .file(url):
            data = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: url) }.value
        }
        guard let picture = await MediaImageLoader.decode(data, maxPixel: maxPixel) else { throw PictureLoadError.undecodable }
        return picture
    }

    /// A picture the page shows itself (anything else is drawn by Quick Look or shown as a card).
    static func isPicture(_ entry: FileEntry) -> Bool {
        entry.kind == .image && FilePaths.extension(of: entry.name) != "svg"
    }
}

/// A loaded picture on the page: the picture itself (a still, or its animation), and what the person can ask of an animation
/// that is held still: Play for one that Reduce Motion stopped or that was too big to play by itself.
private struct PictureStage: View {
    let picture: Picture

    /// The animation decoded after Play was pressed on a picture that was too big to play unasked.
    @State private var upgraded: Picture?
    /// Play was pressed: the animation runs even with Reduce Motion on.
    @State private var playRequested = false
    @State private var isPreparing = false
    @State private var cannotPlay = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shown: Picture { upgraded ?? picture }
    /// The animation is running (or about to).
    private var isMoving: Bool { shown.animation != nil && (!reduceMotion || playRequested) }

    var body: some View {
        ZStack {
            ZoomableImage(picture: shown, forcesPlayback: playRequested)
                .id(ObjectIdentifier(shown))
            if !isMoving, let badge = shown.badge {
                AnimationBadge(text: badge)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(Theme.Spacing.m)
            }
            if !isMoving, shown.isAnimated {
                playControl
            }
        }
    }

    @ViewBuilder private var playControl: some View {
        if cannotPlay {
            Label("Too large to play", systemImage: "exclamationmark.triangle")
                .font(.footnote.weight(.medium))
                .padding(.horizontal, Theme.Spacing.m)
                .padding(.vertical, Theme.Spacing.s)
                .background(.regularMaterial, in: Capsule())
                .accessibilityIdentifier("artifacts.detail.picture.toolarge")
        } else {
            Button(action: play) {
                ZStack {
                    if isPreparing {
                        ProgressView()
                    } else {
                        Image(systemName: "play.fill").font(.title)
                    }
                }
                .frame(width: 64, height: 64)
                .background(.regularMaterial, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(isPreparing)
            .accessibilityLabel("Play animation")
            .accessibilityIdentifier("artifacts.detail.picture.play")
        }
    }

    private func play() {
        guard let source = shown.deferredAnimation else {
            playRequested = true
            return
        }
        isPreparing = true
        Task {
            let decoded = await MediaImageLoader.decode(source.data, maxPixel: ArtifactPictureView.maxPixel, limits: .requested)
            isPreparing = false
            if let decoded, decoded.animation != nil {
                upgraded = decoded
                playRequested = true
            } else {
                cannotPlay = true
            }
        }
    }
}

/// The picture at the size of the page, aspect-fit, with pinch and double-tap zoom. An animation is a layer that plays by itself.
private struct ZoomableImage: UIViewRepresentable {
    let picture: Picture
    let forcesPlayback: Bool

    func makeUIView(context: Context) -> ZoomScrollView { ZoomScrollView(picture: picture, forcesPlayback: forcesPlayback) }

    func updateUIView(_ view: ZoomScrollView, context: Context) {
        view.forcesPlayback = forcesPlayback
    }

    static func dismantleUIView(_ view: ZoomScrollView, coordinator: ()) {
        view.tearDown()
    }
}

private final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
    private let content: UIView
    private let animation: AnimatedImageView?

    var forcesPlayback: Bool {
        get { animation?.forcesPlayback ?? false }
        set { animation?.forcesPlayback = newValue }
    }

    init(picture: Picture, forcesPlayback: Bool) {
        if picture.animation != nil {
            let view = AnimatedImageView(fit: .fit, frameCacheBytes: AnimatedPictureView.pageCacheBytes)
            view.forcesPlayback = forcesPlayback
            view.show(picture)
            content = view
            animation = view
        } else {
            let view = UIImageView(image: picture.image)
            view.contentMode = .scaleAspectFit
            content = view
            animation = nil
        }
        super.init(frame: .zero)
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 6
        bouncesZoom = true
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        addSubview(content)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        isAccessibilityElement = true
        accessibilityTraits = .image
        accessibilityLabel = picture.isAnimated ? "Animated picture" : "Picture"
    }

    required init?(coder: NSCoder) { nil }

    func tearDown() { animation?.tearDown() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard zoomScale == minimumZoomScale else { return }
        content.frame = CGRect(origin: .zero, size: bounds.size)
        contentSize = bounds.size
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { content }

    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
        guard zoomScale == minimumZoomScale else {
            setZoomScale(minimumZoomScale, animated: true)
            return
        }
        let point = gesture.location(in: content)
        let scale: CGFloat = 3
        let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
        zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }
}
