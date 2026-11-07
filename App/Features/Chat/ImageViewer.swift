import HermesChat
import SwiftUI

/// Full-screen image with pinch / double-tap zoom, pan, and swipe-down to dismiss while not zoomed. The toolbar under it
/// offers what the thumbnail's long-press menu does: Copy, Save to Photos, Share.
struct ImageViewer: View {
    let attachment: MessageAttachment
    let images: MediaImageLoader
    let onClose: () -> Void

    @State private var image: UIImage?
    @State private var failed = false
    @State private var scale: CGFloat = 1
    @State private var settledScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var settledOffset: CGSize = .zero
    @State private var toast: ToastMessage?

    /// Long edge (pixels) the viewer decodes; enough to zoom into a phone photo.
    private static let maxPixel: CGFloat = 2400
    private static let maxZoom: CGFloat = 5
    private static let dismissDistance: CGFloat = 120

    /// Fades the black backdrop while the image is dragged down to dismiss.
    private var backdropOpacity: Double {
        scale > 1 ? 1 : max(0.3, 1 - Double(abs(offset.height)) / 400)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(backdropOpacity).ignoresSafeArea()
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(zoom)
                    .simultaneousGesture(pan)
                    .onTapGesture(count: 2) { toggleZoom() }
                    .transition(.opacity)
                    .accessibilityLabel(attachment.name)
                    .accessibilityIdentifier("imageviewer.image")
            } else if failed {
                ContentUnavailableView("Couldn't load image", systemImage: "photo")
                    .foregroundStyle(.white)
            } else {
                ProgressView().tint(.white)
            }
        }
        .overlay(alignment: .topTrailing) {
            Button { onClose() } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: .circle)
            }
            .padding()
            .accessibilityLabel("Close")
            .accessibilityIdentifier("imageviewer.close")
        }
        .overlay(alignment: .bottom) { actionBar }
        .toast($toast)
        .animation(.smooth(duration: 0.2), value: image == nil)
        .task {
            image = await images.image(for: attachment, maxPixel: Self.maxPixel)
            failed = image == nil
        }
    }

    /// Copy, Save to Photos and Share as icon buttons in a glass capsule; it fades with the backdrop while the picture is
    /// dragged away.
    private var actionBar: some View {
        HStack(spacing: 0) {
            barButton("doc.on.doc", "Copy", "imageviewer.copy") {
                toast = await ImageActions.copy(attachment, images: images)
            }
            barButton("square.and.arrow.down", "Save to Photos", "imageviewer.save") {
                toast = await ImageActions.save(attachment, images: images)
            }
            ShareLink(item: SharedImage(attachment: attachment, images: images), preview: sharePreview) {
                barGlyph("square.and.arrow.up")
            }
            .accessibilityLabel("Share")
            .accessibilityIdentifier("imageviewer.share")
        }
        .glassEffect(.regular, in: .capsule)
        .padding(.bottom, Theme.Spacing.l)
        .opacity(image == nil ? 0 : backdropOpacity)
        .allowsHitTesting(image != nil)
    }

    private var sharePreview: SharePreview<Image, Never> {
        SharePreview(attachment.name, image: Image(uiImage: image ?? UIImage()))
    }

    private func barGlyph(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 56, height: 48)
            .contentShape(Rectangle())
    }

    private func barButton(
        _ symbol: String, _ label: String, _ identifier: String, action: @escaping () async -> Void
    ) -> some View {
        Button { Task { await action() } } label: { barGlyph(symbol) }
            .accessibilityLabel(label)
            .accessibilityIdentifier(identifier)
    }

    private var zoom: some Gesture {
        MagnifyGesture()
            .onChanged { scale = min(Self.maxZoom, max(1, settledScale * $0.magnification)) }
            .onEnded { _ in
                settledScale = scale
                if scale <= 1.01 { withAnimation(.smooth) { reset() } }
            }
    }

    private var pan: some Gesture {
        DragGesture()
            .onChanged { value in
                offset = CGSize(
                    width: scale > 1 ? settledOffset.width + value.translation.width : 0,
                    height: settledOffset.height + value.translation.height
                )
            }
            .onEnded { value in
                if scale <= 1.01, abs(value.translation.height) > Self.dismissDistance {
                    onClose()
                } else if scale <= 1.01 {
                    withAnimation(.smooth) { reset() }
                } else {
                    settledOffset = offset
                }
            }
    }

    private func toggleZoom() {
        withAnimation(.smooth) {
            if scale > 1 {
                reset()
            } else {
                scale = 2.5
                settledScale = 2.5
            }
        }
    }

    private func reset() {
        scale = 1
        settledScale = 1
        offset = .zero
        settledOffset = .zero
    }
}
