import HermesChat
import SwiftUI

/// Full-screen image with pinch / double-tap zoom, pan, and swipe-down to dismiss while not zoomed.
struct ImageViewer: View {
    let attachment: MessageAttachment
    let images: MediaImageLoader

    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var failed = false
    @State private var scale: CGFloat = 1
    @State private var settledScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var settledOffset: CGSize = .zero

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
            Button { dismiss() } label: {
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
        .presentationBackground(.clear)
        .animation(.smooth(duration: 0.2), value: image == nil)
        .task {
            image = await images.image(for: attachment, maxPixel: Self.maxPixel)
            failed = image == nil
        }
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
                    dismiss()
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
