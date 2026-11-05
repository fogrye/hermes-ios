import SwiftUI

/// Replaces the text field while recording: cancel, live level meter, elapsed time, done.
struct RecordingBar: View {
    let model: ComposerViewModel

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Button(action: model.cancelDictation) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .background(.quaternary, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel recording")
            .accessibilityIdentifier("composer.record.cancel")

            Circle()
                .fill(.red)
                .frame(width: 8, height: 8)
                .phaseAnimator([0.35, 1]) { view, opacity in view.opacity(opacity) } animation: { _ in .easeInOut(duration: 0.6) }
                .accessibilityHidden(true)

            LevelMeter(level: model.level)
                .frame(height: 30)
                .accessibilityHidden(true)

            Text(ChatFormat.clock(model.elapsed))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityLabel("Recording, \(Int(model.elapsed)) seconds")
                .accessibilityIdentifier("composer.record.elapsed")

            Button(action: model.finishDictation) {
                Image(systemName: "checkmark")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Color.accentColor, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Finish recording")
            .accessibilityIdentifier("composer.record.done")
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.recording")
    }
}

/// "Transcribing" with a shimmer while the voice note turns into text.
struct TranscribingBar: View {
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .background(.quaternary, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel transcription")
            .accessibilityIdentifier("composer.transcribe.cancel")

            ProgressView().controlSize(.small)
            ShimmerText("Transcribing")
                .font(.body)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.transcribing")
    }
}

/// Scrolling bars of recent microphone levels (newest on the right).
struct LevelMeter: View {
    let level: Float
    var barCount = 36

    @State private var samples: [Float]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(level: Float, barCount: Int = 36) {
        self.level = level
        self.barCount = barCount
        _samples = State(initialValue: Array(repeating: 0, count: barCount))
    }

    var body: some View {
        GeometryReader { proxy in
            HStack(alignment: .center, spacing: 3) {
                ForEach(samples.indices, id: \.self) { index in
                    Capsule()
                        .fill(Color.accentColor.opacity(0.35 + 0.65 * Double(index) / Double(max(1, samples.count - 1))))
                        .frame(width: 3, height: max(3, CGFloat(samples[index]) * proxy.size.height))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        }
        .onChange(of: level) { _, newLevel in
            var next = samples
            next.removeFirst()
            next.append(min(1, max(0, newLevel)))
            if reduceMotion {
                samples = next
            } else {
                withAnimation(.linear(duration: 0.06)) { samples = next }
            }
        }
    }
}
