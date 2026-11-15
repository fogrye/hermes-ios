import SwiftUI

/// Settings → Chat → Working Indicator: the glyph before "Thinking" while Hermes works, the Hermes CLI's `/indicator` styles
/// (and "Off"). Every row shows its style in motion, and the status line at the top is the real one, so the choice is seen
/// as the chat will draw it. The choice applies at once, also to a chat that is open.
struct WorkingIndicatorSettingsView: View {
    @Bindable var preferences: Preferences

    /// The preview's timer starts when the screen does.
    @State private var started = Date()

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                GraphiteGroup(title: "Preview") {
                    StatusLine(text: StatusLabel.thinking, startedAt: started, indicator: preferences.workingIndicator)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 50)
                        .accessibilityIdentifier("settings.workingIndicator.preview")
                }
                GraphiteGroup(
                    footer: "Shown before \u{201C}Thinking\u{201D} while Hermes works. These are the styles of the Hermes CLI\u{2019}s "
                        + "/indicator command; the choice is for this iPhone only."
                ) {
                    ForEach(WorkingIndicatorStyle.allCases) { style in
                        Button {
                            preferences.workingIndicator = style
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(style.title).font(.callout).foregroundStyle(Theme.ink)
                                    Text(style.detail).font(.footnote).foregroundStyle(Theme.ink2)
                                        .multilineTextAlignment(.leading)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                WorkingIndicatorGlyph(style: style)
                                    .font(.system(.subheadline, design: .monospaced))
                                    .foregroundStyle(Theme.ink2)
                                    .frame(minWidth: 52, alignment: .trailing)
                                Image(systemName: "checkmark")
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundStyle(Theme.ink)
                                    .opacity(preferences.workingIndicator == style ? 1 : 0)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .frame(maxWidth: .infinity, minHeight: 64)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(preferences.workingIndicator == style ? .isSelected : [])
                        .accessibilityIdentifier("settings.workingIndicator.\(style.rawValue)")
                    }
                }
            }
            .frame(maxWidth: Theme.Layout.columnWidth)
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.top, Theme.Spacing.l)
            .padding(.bottom, Theme.Spacing.xl)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.ground)
        .navigationTitle("Working Indicator")
        .navigationBarTitleDisplayMode(.inline)
    }
}
