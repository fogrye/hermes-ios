import HermesCore
import HermesVoice
import SwiftUI

/// Replaces the composer's field row while a voice note is recorded and turned into text (it swaps in through
/// `BarSwapRow`, like the voice bar): cancel, then the elapsed time with the level meter and a done button while recording,
/// "Transcribing" while the note becomes text. One view for both states with one height and one cancel button, so the step
/// from recording to transcribing only cross-fades the middle and nothing moves.
struct DictationBar: View {
    let model: ComposerViewModel

    /// The last state of a running dictation: the bar fades out after dictation ended (its own state is `.idle` by then) and
    /// keeps showing what it showed.
    @State private var lastState: ComposerViewModel.DictationState = .recording
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var isCompact: Bool { verticalSizeClass == .compact }
    /// The hit area of every button, and the round buttons inside it: the composer's own control sizes.
    private var hit: CGFloat { isCompact ? 38 : 44 }
    private var circle: CGFloat { isCompact ? 34 : 40 }
    private var shown: ComposerViewModel.DictationState { model.dictationState == .idle ? lastState : model.dictationState }
    private var isRecording: Bool { shown == .recording }

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            cancelButton
            ZStack {
                recordingContent
                    .opacity(isRecording ? 1 : 0)
                    .accessibilityHidden(!isRecording)
                transcribingContent
                    .opacity(isRecording ? 0 : 1)
                    .accessibilityHidden(isRecording)
            }
            .frame(maxWidth: .infinity)
            doneButton
        }
        .frame(minHeight: isCompact ? 44 : 88)
        .animation(.smooth(duration: 0.2), value: isRecording)
        .onChange(of: model.dictationState) { _, state in
            if state != .idle { lastState = state }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(isRecording ? "composer.recording" : "composer.transcribing")
    }

    // MARK: Contents

    private var recordingContent: some View {
        HStack(spacing: Theme.Spacing.m) {
            PulsingDot(color: Theme.danger, isActive: isRecording)
            RecordingClock(model: model)
            VoiceMeter(levels: model.recordingLevels, phase: .listening, isMuted: false)
                .frame(height: 28)
                .accessibilityHidden(true)
        }
    }

    private var transcribingContent: some View {
        HStack(spacing: Theme.Spacing.s) {
            ProgressView().controlSize(.small)
            ShimmerText("Transcribing")
                .font(.body)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
    }

    // MARK: Buttons

    private var cancelButton: some View {
        Button(action: model.cancelDictation) {
            Image(systemName: "xmark")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Theme.ink)
                .frame(width: circle, height: circle)
                .background(Theme.fill, in: Circle())
                .frame(width: hit, height: hit)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isRecording ? "Cancel recording" : "Cancel transcription")
        .accessibilityIdentifier(isRecording ? "composer.record.cancel" : "composer.transcribe.cancel")
    }

    /// Present while transcribing too (invisible), so the middle never changes width between the two states.
    private var doneButton: some View {
        Button(action: model.finishDictation) {
            Image(systemName: "checkmark")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Theme.ground)
                .frame(width: circle, height: circle)
                .background(Theme.ink, in: Circle())
                .frame(width: hit, height: hit)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isRecording ? 1 : 0)
        .allowsHitTesting(isRecording)
        .accessibilityHidden(!isRecording)
        .accessibilityLabel("Finish recording")
        .accessibilityIdentifier("composer.record.done")
    }
}

/// The recording's elapsed time. Its own view: it re-evaluates once a second (the recorder reports whole seconds), and a
/// bar that is fading out keeps the last time instead of dropping to 0:00.
private struct RecordingClock: View {
    let model: ComposerViewModel
    @State private var shown: TimeInterval = 0

    var body: some View {
        Text(ChatFormat.clock(shown))
            .font(.system(.subheadline, design: .monospaced, weight: .medium))
            .foregroundStyle(Theme.ink)
            .accessibilityLabel("Recording, \(Int(shown)) seconds")
            .accessibilityIdentifier("composer.record.elapsed")
            .onChange(of: model.elapsed, initial: true) { _, elapsed in
                if model.dictationState == .recording { shown = elapsed }
            }
    }
}
