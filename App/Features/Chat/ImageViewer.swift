import HermesChat
import SwiftUI

/// Full-screen image with pinch / double-tap zoom and pan.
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

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(zoom.simultaneously(with: pan))
                    .onTapGesture(count: 2) { toggleZoom() }
                    .transition(.opacity)
                    .accessibilityLabel(attachment.name)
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
        .animation(.smooth(duration: 0.2), value: image == nil)
        .task {
            image = await images.image(for: attachment, maxPixel: 2400)
            failed = image == nil
        }
    }

    private var zoom: some Gesture {
        MagnifyGesture()
            .onChanged { scale = max(1, settledScale * $0.magnification) }
            .onEnded { _ in
                settledScale = scale
                if scale <= 1.01 { reset() }
            }
    }

    private var pan: some Gesture {
        DragGesture()
            .onChanged { value in
                guard scale > 1 else { return }
                offset = CGSize(width: settledOffset.width + value.translation.width, height: settledOffset.height + value.translation.height)
            }
            .onEnded { _ in settledOffset = offset }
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

/// Floating "jump to latest" button with a pulsing dot while the turn is still streaming.
struct ScrollToBottomButton: View {
    let isStreaming: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.down")
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .glassEffect(.regular.interactive(), in: .circle)
                .overlay(alignment: .topTrailing) {
                    if isStreaming {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 10, height: 10)
                            .phaseAnimator([false, true]) { view, phase in
                                view.scaleEffect(phase ? 1.25 : 0.9)
                            } animation: { _ in .easeInOut(duration: 0.7) }
                            .offset(x: -2, y: 2)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isStreaming ? "Scroll to latest, Hermes is replying" : "Scroll to latest")
        .accessibilityIdentifier("chat.scrollToBottom")
    }
}
