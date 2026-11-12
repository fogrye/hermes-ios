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
    @State private var load: PictureLoad
    @State private var attempt = 0

    init(source: Source, modified: Date? = nil) {
        self.modified = modified
        _load = State(initialValue: PictureLoad { try await Self.fetch(source) })
    }

    var body: some View {
        ZStack {
            Color(.secondarySystemBackground)
            switch load.phase {
            case .loading:
                VStack(spacing: Theme.Spacing.m) {
                    ProgressView()
                    Text("Loading picture…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("artifacts.detail.picture.loading")
            case let .loaded(image):
                ZoomableImage(image: image)
                    .transition(.opacity)
            case let .failed(message):
                ContentUnavailableView {
                    Label("Can't Load Picture", systemImage: "photo")
                } description: {
                    Text(message)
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

    private static func fetch(_ source: Source) async throws -> UIImage {
        let data: Data
        switch source {
        case let .host(entry, store):
            data = try await store.pictureData(entry)
        case let .file(url):
            data = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: url) }.value
        }
        guard let image = await MediaImageLoader.decode(data, maxPixel: maxPixel) else { throw PictureLoadError.undecodable }
        return image
    }

    /// A picture the page shows itself (anything else is drawn by Quick Look or shown as a card).
    static func isPicture(_ entry: FileEntry) -> Bool {
        entry.kind == .image && FilePaths.extension(of: entry.name) != "svg"
    }
}

/// The picture at the size of the page, aspect-fit, with pinch and double-tap zoom.
private struct ZoomableImage: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> ZoomScrollView { ZoomScrollView(image: image) }

    func updateUIView(_ view: ZoomScrollView, context: Context) {}
}

private final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
    private let imageView: UIImageView

    init(image: UIImage) {
        imageView = UIImageView(image: image)
        super.init(frame: .zero)
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 6
        bouncesZoom = true
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        imageView.contentMode = .scaleAspectFit
        addSubview(imageView)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        isAccessibilityElement = true
        accessibilityTraits = .image
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard zoomScale == minimumZoomScale else { return }
        imageView.frame = CGRect(origin: .zero, size: bounds.size)
        contentSize = bounds.size
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
        guard zoomScale == minimumZoomScale else {
            setZoomScale(minimumZoomScale, animated: true)
            return
        }
        let point = gesture.location(in: imageView)
        let scale: CGFloat = 3
        let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
        zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }
}
