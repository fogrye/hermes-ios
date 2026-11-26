import SwiftUI

/// Floating "jump to latest" button. Status colours follow the app convention: a pulsing blue dot while the agent is
/// still replying (working), a neutral dot when a side answer (`/btw`, `/background`) arrived below the visible part.
/// Yellow is reserved for "needs your input".
struct ScrollToBottomButton: View {
    let isStreaming: Bool
    var hasNewCard = false
    /// Whether the streaming dot pulses (a button that has faded out stops spending frames on it).
    var pulses = true
    /// How much the drawn button is scaled (the fade in and out shrinks it): its tap target and accessibility frame stay
    /// the full 44 pt, a button that is fading out is not a 35 pt one.
    var scale: CGFloat = 1
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.down")
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.ink)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(width: 44, height: 44)
                .glassEffect(.regular.interactive(), in: .circle)
                .overlay(alignment: .topTrailing) {
                    if isStreaming {
                        PulsingDot(color: Theme.working, size: 10, isActive: pulses)
                            .offset(x: -2, y: 2)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .overlay(alignment: .topLeading) {
                    if hasNewCard {
                        Circle().fill(Theme.unread).frame(width: 12, height: 12)
                            .overlay(Circle().strokeBorder(.background, lineWidth: 2))
                            .offset(x: 2, y: 2)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .scaleEffect(scale)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        // On iOS 26.5 a glass effect inside a button's label made the accessibility element the 13 x 16 pt arrow alone (27.2:
        // the 44 pt button): XCUITest taps on it did nothing while a finger worked (VoiceOver was not tried). One element for
        // the whole 44 pt circle restores them; the dots are decoration the label already says.
        .contentShape(.circle)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(label)
        .accessibilityIdentifier("chat.scrollToBottom")
    }

    private var label: String {
        let base = isStreaming ? "Scroll to latest, Hermes is replying" : "Scroll to latest"
        return hasNewCard ? "\(base), a new answer is below" : base
    }
}

/// The jump button on the bottom edge of the room between the navigation bar and the composer. A phone on its side can leave
/// less than the button needs (keyboard up, a queue under the field): it would then ride up over the bar's own buttons, so it
/// waits for room.
///
/// The button is always in the layout and only its opacity and scale change (toward its own centre, like Messages': a quick
/// fade with a slight shrink, the same way in and out, Reduce Motion: the fade alone). It is never inserted or removed, so
/// nothing about its position animates with it: a transition on a view that fills the room scales toward the room's centre
/// and the button flew across the screen while it faded. Its dots are part of what fades: they are not updated while it is
/// out (and not animated away on their own when the end is reached), and a button that comes back shows what is current.
/// And on a phone whose screen is as wide as the reading column the text runs close to the trailing edge, where the button
/// would cover its last letters: the button then moves out towards the edge, over the safe area beside the text (the notch
/// side's margin of a phone on its side), as far as it must to clear the text.
struct JumpButtonLayer: View {
    let isShown: Bool
    let isStreaming: Bool
    var hasNewCard = false
    let action: () -> Void

    /// The room the button needs: its 44 pt, the gap under it and the same above.
    static let room: CGFloat = 60
    static let buttonSize: CGFloat = 44
    /// The gap kept between the button and the text beside it, and the least it keeps from the edge of the screen.
    private static let gap: CGFloat = 4
    private static let minimumEdge: CGFloat = 8
    /// How small it is when it is out.
    static let hiddenScale: CGFloat = 0.8
    static let fade = Animation.smooth(duration: 0.2)

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// What the dots show: follows the props while the button is in, stays as it was while it is out.
    @State private var dots: Dots
    /// Whether the pulsing dot still runs: it stops once the button has faded out.
    @State private var live: Bool

    init(isShown: Bool, isStreaming: Bool, hasNewCard: Bool = false, action: @escaping () -> Void) {
        self.isShown = isShown
        self.isStreaming = isStreaming
        self.hasNewCard = hasNewCard
        self.action = action
        _dots = State(initialValue: Dots(isStreaming: isStreaming, hasNewCard: hasNewCard))
        _live = State(initialValue: isShown)
    }

    private struct Dots: Equatable {
        var isStreaming: Bool
        var hasNewCard: Bool
    }

    var body: some View {
        GeometryReader { proxy in
            let visible = isShown && proxy.size.height >= Self.room
            ScrollToBottomButton(
                isStreaming: dots.isStreaming, hasNewCard: dots.hasNewCard, pulses: live,
                scale: visible || reduceMotion ? 1 : Self.hiddenScale, action: action
            )
                .opacity(visible ? 1 : 0)
                .animation(Self.fade, value: visible)
                .allowsHitTesting(visible)
                .accessibilityHidden(!visible)
                .padding(.trailing, Self.trailingPadding(width: proxy.size.width, insets: proxy.safeAreaInsets))
                .padding(.bottom, Theme.Spacing.s)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .onChange(of: Dots(isStreaming: isStreaming, hasNewCard: hasNewCard)) { _, current in
                    guard visible else { return }
                    withAnimation(Self.fade) { dots = current }
                }
                .onChange(of: visible) { _, nowVisible in
                    guard nowVisible else { return }
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { dots = Dots(isStreaming: isStreaming, hasNewCard: hasNewCard) }
                }
                .task(id: visible) {
                    if visible {
                        live = true
                    } else {
                        try? await Task.sleep(for: .milliseconds(400))
                        live = false
                    }
                }
        }
        // The whole width of the window: the safe area is where the button may have to go.
        .ignoresSafeArea(.container, edges: .horizontal)
    }

    /// The button's distance from the window's trailing edge. `width` is the window's, `insets` its safe area. Normally the
    /// button is `Theme.Spacing.l` inside the safe area; when the reading column's text (inset by the same margin) would be
    /// under it, the button goes out as far as the text's edge less the button and a gap, if that still leaves a margin to the
    /// edge of the screen, else it stays where it was (over the text, as a floating button does on a phone held upright).
    static func trailingPadding(width: CGFloat, insets: EdgeInsets) -> CGFloat {
        let margin = Theme.Spacing.l
        let usual = insets.trailing + margin
        let available = width - insets.leading - insets.trailing
        let textEdge = insets.trailing + (available - min(available, Theme.Layout.columnWidth)) / 2 + margin
        let clearing = textEdge - buttonSize - gap
        return clearing >= usual ? usual : (clearing >= minimumEdge ? clearing : usual)
    }
}
