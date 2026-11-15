import SwiftUI

/// The Chats search while it is open (the Search board): a full-width glass capsule field and a separate glass close circle,
/// at the top of the screen under the status bar (the navigation and tab bars are hidden meanwhile). The text is the list model's `searchText`.
struct ChatSearchBar: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    var close: () -> Void

    var body: some View {
        GlassEffectContainer(spacing: Theme.Spacing.s) {
            HStack(spacing: Theme.Spacing.s) {
                HStack(spacing: Theme.Spacing.s) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.ink2).accessibilityHidden(true)
                    TextField("Search sessions", text: $text)
                        .focused(focused)
                        .submitLabel(.search)
                        .onSubmit { focused.wrappedValue = false }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .foregroundStyle(Theme.ink)
                        .accessibilityIdentifier("chats.searchField")
                    if !text.isEmpty {
                        Button { text = "" } label: {
                            Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(Theme.ink2)
                                .frame(width: 30, height: 30)
                                .background(Theme.fill, in: .circle)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear")
                        .accessibilityIdentifier("chats.searchClear")
                    }
                }
                .padding(.leading, 14).padding(.trailing, 8)
                .frame(minHeight: 46)
                .glassEffect(.regular, in: .capsule)
                Button(action: close) {
                    Image(systemName: "xmark").font(.body.weight(.semibold)).foregroundStyle(Theme.ink)
                        .frame(width: 46, height: 46)
                        .glassEffect(.regular.interactive(), in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close search")
                .accessibilityIdentifier("chats.searchClose")
            }
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.xs)
        // Rows scrolling up under the field row are covered by the ground, fading out just below it (the status bar too).
        .background(alignment: .top) { Theme.ground.ignoresSafeArea(edges: .top) }
        .overlay(alignment: .bottom) {
            LinearGradient(colors: [Theme.ground, Theme.ground.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 16).offset(y: 16).allowsHitTesting(false)
        }
    }
}
