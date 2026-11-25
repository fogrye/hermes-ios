import SwiftUI

/// What the line under a chat's title says: the chat's state, and only while it matters. A chat that is just sitting there
/// has no second line at all (its title is centred in the bar).
enum ChatHeaderState: Equatable {
    case idle
    /// A turn runs (`since`: when it began, `ChatTranscript.turnStartedAt`; `nil` while the start is not known yet).
    case working(since: Date?)
    /// An approval, a question or a prompt waits for the user.
    case waiting
    /// The gateway socket has been unhealthy for longer than `ConnectionStatus`'s grace delay.
    case connecting
    case offline
    case signInRequired
    /// A group chat's driver stopped after its round limit.
    case paused
    /// A group chat that no longer exists.
    case disbanded

    /// The state of a chat from what its screen knows. A lost connection wins over everything (the turn or the card it
    /// shows is stale, and nothing can be answered), then a question for the user over a running turn (the turn is blocked
    /// on it).
    static func of(awaitingInput: Bool, running: Bool, since: Date?, connection: ConnectionStatus.Display?) -> Self {
        switch connection {
        case .connecting: return .connecting
        case .waitingForNetwork: return .offline
        case .signInRequired: return .signInRequired
        case nil: break
        }
        if awaitingInput { return .waiting }
        return running ? .working(since: since) : .idle
    }

    /// The words of the second line (a running turn's timer is drawn after them); `nil` when there is no second line.
    var line: String? {
        switch self {
        case .idle: nil
        case .working: "Working"
        case .waiting: "Waiting for you"
        case .connecting: "Connecting…"
        case .offline: "Offline"
        case .signInRequired: "Sign-in required"
        case .paused: "Paused"
        case .disbanded: "Disbanded"
        }
    }

    /// What VoiceOver says for the state: the words without the changing timer ("Working", not "Working · 0:42").
    var spoken: String? {
        self == .connecting ? "Connecting" : line
    }

    var showsLine: Bool { self != .idle }

    fileprivate var ink: Color {
        switch self {
        case .working: Theme.working
        case .waiting: Theme.waitingInk
        default: Theme.ink3
        }
    }

    fileprivate var dot: Color? {
        switch self {
        case .working: Theme.working
        case .waiting: Theme.needsInput
        default: nil
        }
    }

    /// Every line the header can ever show, the timer at its widest: the header reserves the widest of them, so the width of
    /// the title view (and with it the position of the title in the bar) is the same in every state.
    static let samples = ["Working · 88:88", "Waiting for you", "Connecting…", "Offline", "Sign-in required", "Paused", "Disbanded"]
}

/// The title of a chat in the navigation bar: a small avatar before the title (a tap opens the agent's page), the title
/// (a tap opens its card, when there is one) and, only while the chat is in a state that matters, a line under both.
///
/// **No shift when the state arrives.** The view is always as tall and as wide as it is with the widest line shown
/// (`sizer`: invisible placeholders for the avatar row and for every possible line), so the title view in the bar, and the
/// position of the avatar and the title in it, never change with the state. What the state changes is inside that box: the
/// avatar-and-title row is centred in it while the chat is idle and moves up by half the line's height as the line fades in
/// under it (one 0.25 s `.smooth` animation; a state known when the screen opens is there from the first frame, nothing
/// animates then). Horizontally everything is centred, the line under the row as a whole, so a wider line than the title
/// moves nothing.
///
/// A view of values only: the actions are closures its owner makes from bindings and weak references (the owner's popover
/// and the bar keep them after the screen is gone).
struct ChatHeaderView<Lead: View>: View {
    let title: String
    let state: ChatHeaderState
    /// The agent's name for VoiceOver ("Title, agent, state"); `nil` when the title is the agent's name.
    var agentName: String?
    var showsChevron = false
    /// Opens the title's card; `nil` leaves the title plain.
    var titleAction: (() -> Void)?
    var titleHint = ""
    var leadLabel = ""
    var leadHint = ""
    var leadIdentifier = "chat.agent"
    /// Whether VoiceOver stops at the avatar (a Bot Chat's avatar and title open the same page: one stop is enough).
    var leadIsSpoken = true
    /// Opens the agent's page; `nil` leaves the avatar plain.
    var leadAction: (() -> Void)?
    var titleIdentifier = "chat.title"
    /// The avatar (or the faces) at this size.
    @ViewBuilder var lead: (CGFloat) -> Lead

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The gap between the row and the line under it.
    private static var gap: CGFloat { 1 }

    var body: some View {
        ScaledSize { size in
            ZStack {
                sizer(size)
                VStack(spacing: Self.gap) {
                    row(size)
                    if state.showsLine {
                        line.transition(.opacity)
                    }
                }
            }
        }
        // The bar is 44 pt tall: the title scales with the text size up to the largest ordinary one (as the system's inline
        // titles do); at accessibility sizes two lines would not fit it.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : .smooth(duration: 0.25), value: state.showsLine)
        .animation(.smooth(duration: 0.2), value: state.line)
        .background { GeometryReader { Color.clear.preference(key: ChatHeaderFrameKey.self, value: $0.size) } }
    }

    // MARK: Parts

    private func row(_ size: CGFloat) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            leadView(size)
            titleView
        }
    }

    @ViewBuilder private func leadView(_ size: CGFloat) -> some View {
        let avatar = lead(size).accessibilityHidden(leadAction == nil)
        if let leadAction {
            Button(action: leadAction) { avatar.contentShape(.rect) }
                .buttonStyle(.plain)
                .accessibilityHidden(!leadIsSpoken)
                .accessibilityLabel(leadLabel)
                .accessibilityHint(leadHint)
                .accessibilityIdentifier(leadIdentifier)
        } else {
            avatar
        }
    }

    @ViewBuilder private var titleView: some View {
        let content = titleContent
        if let titleAction {
            Button(action: titleAction) { content.contentShape(.rect) }
                .buttonStyle(.plain)
                .modifier(Spoken(label: spokenLabel, identifier: titleIdentifier, hint: titleHint))
        } else {
            content.modifier(Spoken(label: spokenLabel, identifier: titleIdentifier, hint: titleHint))
        }
    }

    private var titleContent: some View {
        HStack(spacing: 4) {
            // Fits: its own width. Too long: it fills the room and the faded end, which `Text` draws short of the edge by the
            // width of its ellipsis, is pulled back to the edge so the chevron hugs it.
            ViewThatFits(in: .horizontal) {
                titleText.fixedSize(horizontal: true, vertical: false)
                titleText.padding(.trailing, -Self.ellipsisWidth)
            }
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.ink2)
            }
        }
    }

    private var titleText: some View {
        Text(title)
            .font(.headline)
            .fadeTruncation()
            .lineLimit(1)
            .contentTransition(.opacity)
    }

    private static var ellipsisWidth: CGFloat {
        ("\u{2026}" as NSString).size(withAttributes: [.font: UIFont.preferredFont(forTextStyle: .headline)]).width
    }

    private var line: some View {
        HStack(spacing: 5) {
            if let dot = state.dot { StatusDot(color: dot, pulsing: state.isWorking, size: Self.dotSize) }
            if case let .working(since) = state {
                WorkingLabel(since: since)
            } else if let text = state.line {
                Text(text).fadeTruncation().lineLimit(1).contentTransition(.opacity)
            }
        }
        .font(Font.meta(.caption2))
        .foregroundStyle(state.ink)
        .accessibilityHidden(true)
    }

    private static var dotSize: CGFloat { 6 }

    /// "Title, agent, state" for VoiceOver.
    private var spokenLabel: String {
        [title, agentName, state.spoken].compactMap { $0 }.joined(separator: ", ")
    }

    /// Invisible, laid out like the largest the header gets: the avatar row and every line the header can show. It gives
    /// the header its size; the visible parts are centred in it.
    private func sizer(_ size: CGFloat) -> some View {
        VStack(spacing: Self.gap) {
            ZStack {
                Color.clear.frame(width: 1, height: size)
                Text("Ag").font(.headline)
            }
            ZStack {
                ForEach(ChatHeaderState.samples, id: \.self) { sample in
                    HStack(spacing: 5) {
                        Color.clear.frame(width: Self.dotSize * 2.2, height: Self.dotSize * 2.2)
                        Text(sample).lineLimit(1)
                    }
                }
            }
            .font(Font.meta(.caption2))
        }
        .hidden()
        .accessibilityHidden(true)
    }
}

/// The title's VoiceOver element: one header, read "Title, agent, state".
private struct Spoken: ViewModifier {
    let label: String
    let identifier: String
    let hint: String?

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityHint(hint ?? "")
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(identifier)
    }
}

/// Gives its content a length that follows the text size as it is where this view sits (under the header's own cap).
private struct ScaledSize<Content: View>: View {
    @ScaledMetric(relativeTo: .headline) private var size: CGFloat = 24
    let content: (CGFloat) -> Content

    init(@ViewBuilder content: @escaping (CGFloat) -> Content) {
        self.content = content
    }

    var body: some View { content(size) }
}

/// The size of the whole header (read by the tests: it must be the same in every state).
struct ChatHeaderFrameKey: PreferenceKey {
    static let defaultValue = CGSize.zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}

extension ChatHeaderState {
    var isWorking: Bool {
        if case .working = self { true } else { false }
    }
}

/// "Working · m:ss" for a running turn: only the timer redraws each second, and its slot is reserved for "mm:ss" (with its
/// separator) from the first frame, also while the start is not known yet (a Bot Chat the list calls working, before its
/// resume says when the turn began), so the timer arrives in place and the line does not move until the turn passes ten
/// minutes.
struct WorkingLabel: View {
    let since: Date?

    var body: some View {
        HStack(spacing: 0) {
            Text("Working").fadeTruncation().lineLimit(1)
            ZStack(alignment: .leading) {
                Text(" · 88:88").hidden()
                if let since {
                    TimelineView(.periodic(from: since, by: 1)) { context in
                        Text(" · " + ChatFormat.clock(max(0, context.date.timeIntervalSince(since))))
                    }
                }
            }
            .monospacedDigit()
            .fixedSize()
        }
    }
}
