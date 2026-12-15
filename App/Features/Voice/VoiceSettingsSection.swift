import SwiftUI

/// Settings: how a voice conversation listens, when it sends, and who speaks the replies.
struct VoiceSettingsSection: View {
    @Bindable var preferences: Preferences

    var body: some View {
        GraphiteGroup(title: "Voice") {
            menuRow("Talk Mode", value: preferences.voiceTalkMode.title, id: "settings.voice.talkMode") {
                Picker("Talk Mode", selection: $preferences.voiceTalkMode) {
                    ForEach(VoiceTalkMode.allCases) { Text($0.title).tag($0) }
                }
            }
            menuRow("Pause Before Sending", value: preferences.voicePause.title, id: "settings.voice.pause") {
                Picker("Pause Before Sending", selection: $preferences.voicePause) {
                    ForEach(VoicePauseLength.allCases) { Text($0.title).tag($0) }
                }
            }
            menuRow("Spoken Replies", value: preferences.voiceSpeechSource.title, id: "settings.voice.speech") {
                Picker("Spoken Replies", selection: $preferences.voiceSpeechSource) {
                    ForEach(VoiceSpeechSource.allCases) { Text($0.title).tag($0) }
                }
            }
            Toggle("Interrupt by Speaking", isOn: $preferences.voiceBargeIn)
                .accessibilityIdentifier("settings.voice.bargeIn")
            Toggle("Voice Sounds", isOn: $preferences.voiceSounds)
                .accessibilityIdentifier("settings.voice.sounds")
            Toggle("Approve by Voice", isOn: $preferences.voiceApproveByVoice)
                .accessibilityIdentifier("settings.voice.approveByVoice")
        }
        .toggleStyle(GraphiteToggleStyle())
    }

    /// A row whose value is chosen from a menu: title, the chosen value and a chevron (as in the other Settings groups).
    private func menuRow<Options: View>(
        _ title: String, value: String, id: String, @ViewBuilder options: () -> Options
    ) -> some View {
        Menu {
            options()
        } label: {
            GraphiteRow(title: title) {
                GraphiteValue(text: value)
                GraphiteChevron()
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}
