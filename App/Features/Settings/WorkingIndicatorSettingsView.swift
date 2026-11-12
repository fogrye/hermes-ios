import SwiftUI

/// Settings → Chat → Working Indicator: the glyph before "Thinking" while Hermes works, the Hermes CLI's `/indicator` styles
/// (and "Off"). Every row shows its style in motion, and the status line at the top is the real one, so the choice is seen
/// as the chat will draw it. The choice applies at once, also to a chat that is open.
struct WorkingIndicatorSettingsView: View {
    @Bindable var preferences: Preferences

    /// The preview's timer starts when the screen does.
    @State private var started = Date()

    var body: some View {
        List {
            Section {
                StatusLine(text: StatusLabel.thinking, startedAt: started, indicator: preferences.workingIndicator)
                    .padding(.vertical, Theme.Spacing.xs)
                    .accessibilityIdentifier("settings.workingIndicator.preview")
            } header: {
                Text("Preview")
            }

            Section {
                ForEach(WorkingIndicatorStyle.allCases) { style in
                    Button {
                        preferences.workingIndicator = style
                    } label: {
                        HStack(spacing: Theme.Spacing.m) {
                            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                                Text(style.title).foregroundStyle(.primary)
                                Text(style.detail).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: Theme.Spacing.m)
                            WorkingIndicatorGlyph(style: style).foregroundStyle(.secondary)
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                                .opacity(preferences.workingIndicator == style ? 1 : 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(preferences.workingIndicator == style ? .isSelected : [])
                    .accessibilityIdentifier("settings.workingIndicator.\(style.rawValue)")
                }
            } footer: {
                Text(
                    "Shown before \"Thinking\" while Hermes works. These are the styles of the Hermes CLI's /indicator command; "
                        + "the choice is for this iPhone only."
                )
            }
        }
        .navigationTitle("Working Indicator")
        .navigationBarTitleDisplayMode(.inline)
    }
}
