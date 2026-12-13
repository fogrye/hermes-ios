import SwiftUI

/// What the line under a chat's title says: the chat's state, and only while it matters. A chat that is just sitting there
/// has no second line at all (its title is centred in the bar).
enum ChatHeaderState: Equatable {
    case idle
    /// A turn runs (`since`: when it began, `ChatTranscript.turnStartedAt`; `nil` while the start is not known yet).
    case working(since: Date?)
    /// The parent's turn has ended while this many delegate agents still run (queued or running).
    case agents(Int)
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
    static func of(
        awaitingInput: Bool, running: Bool, since: Date?, connection: ConnectionStatus.Display?, agents: Int = 0
    ) -> Self {
        switch connection {
        case .connecting: return .connecting
        case .waitingForNetwork: return .offline
        case .signInRequired: return .signInRequired
        case nil: break
        }
        if awaitingInput { return .waiting }
        if running { return .working(since: since) }
        return agents > 0 ? .agents(agents) : .idle
    }

    /// The words of the second line (a running turn's timer is drawn after them); `nil` when there is no second line.
    var line: String? {
        switch self {
        case .idle: nil
        case .working: "Working"
        case let .agents(count): count == 1 ? "hermes · 1 agent working" : "hermes · \(count) agents working"
        case .waiting: "Waiting for you"
        case .connecting: "Connecting…"
        case .offline: "Offline"
        case .signInRequired: "Sign-in required"
        case .paused: "Paused"
        case .disbanded: "Disbanded"
        }
    }

    var showsLine: Bool { self != .idle }

    fileprivate var ink: Color {
        switch self {
        case .working, .agents: Theme.working
        case .waiting: Theme.waitingInk
        default: Theme.ink3
        }
    }

    fileprivate var dot: Color? {
        switch self {
        case .working, .agents: Theme.working
        case .waiting: Theme.needsInput
        default: nil
        }
    }

    /// Every line the header can ever show, the timer at its widest: the header reserves the widest of them, so the width of
    /// the title view (and with it the position of the title in the bar) is the same in every state.
    static let samples = [
        "Working · 88:88", "hermes · 88 agents working", "Waiting for you", "Connecting…", "Offline", "Sign-in required", "Paused",
        "Disbanded",
    ]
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
            CentredInSizer {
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

    private var titleContent: some View { FadingTitle(title: title, showsChevron: showsChevron) }

    private var line: some View {
        HStack(spacing: 5) {
            if let dot = state.dot { StatusDot(color: dot, pulsing: state.isWorking || state.isAgents, size: Self.dotSize) }
            if case let .working(since) = state {
                WorkingLabel(since: since)
            } else if let text = state.line {
                Text(text).fadeTruncation().lineLimit(1).contentTransition(.opacity)
            }
        }
        .font(Font.meta(.caption2))
        .foregroundStyle(state.ink)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("chat.header.state")
    }

    private static var dotSize: CGFloat { 6 }

    /// "Title, agent" for VoiceOver; the state line is its own element (`chat.header.state`).
    private var spokenLabel: String {
        [title, agentName].compactMap { $0 }.joined(separator: ", ")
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

/// The title and its chevron. A title that fits is its own width; a longer one fills the room the bar leaves and its end fades
/// out *inside its own frame* (never wider than its view: at any text size the frame is the view). `Text` draws that fade
/// where its ellipsis would be, so the last `ellipsis` points of the frame are empty; the chevron moves back over half of them
/// (the cleared part: the fade is gone by the middle of the ellipsis) so it hugs the faded end instead of floating after a gap,
/// and never over a glyph. One formula for every width (`ChevronAfterTitle`): no choice between two layouts that a hair of
/// difference in the proposed width could flip, so the title is laid out the same in every state.
private struct FadingTitle: View {
    let title: String
    let showsChevron: Bool

    /// The size the header's cap leaves (this view is inside it): the ellipsis is measured at the size it is drawn.
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        if showsChevron {
            ChevronAfterTitle(spacing: 4, overlap: ellipsisWidth / 2, rightToLeft: direction == .rightToLeft) {
                text
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.ink2)
            }
        } else {
            text
        }
    }

    private var text: some View {
        Text(title)
            .font(.headline)
            .fadeTruncation()
            .lineLimit(1)
            .contentTransition(.opacity)
    }

    private var ellipsisWidth: CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: Self.category(typeSize))
        let font = UIFont.preferredFont(forTextStyle: .headline, compatibleWith: traits)
        return ("\u{2026}" as NSString).size(withAttributes: [.font: font]).width
    }

    private static func category(_ size: DynamicTypeSize) -> UIContentSizeCategory {
        switch size {
        case .xSmall: .extraSmall
        case .small: .small
        case .medium: .medium
        case .large: .large
        case .xLarge: .extraLarge
        case .xxLarge: .extraExtraLarge
        case .xxxLarge: .extraExtraExtraLarge
        case .accessibility1: .accessibilityMedium
        case .accessibility2: .accessibilityLarge
        case .accessibility3: .accessibilityExtraLarge
        case .accessibility4: .accessibilityExtraExtraLarge
        case .accessibility5: .accessibilityExtraExtraExtraLarge
        @unknown default: .large
        }
    }
}

/// Title text, then its chevron, `spacing` apart: as wide as the two together, or as the room it is given when that is less.
/// Short of room the text is narrowed and the chevron slides back over the cleared end of the text's fade, by as much as the
/// room is short, up to `overlap`; further short, the text is truncated. So nothing jumps where the text stops fitting.
private struct ChevronAfterTitle: Layout {
    let spacing: CGFloat
    let overlap: CGFloat
    let rightToLeft: Bool

    private struct Plan {
        let size: CGSize
        let text: CGSize
        let chevron: CGSize
        /// The chevron's distance from the text's leading edge.
        let chevronOffset: CGFloat
    }

    private func plan(width proposed: CGFloat?, _ subviews: Subviews) -> Plan {
        let text = subviews[0].sizeThatFits(.unspecified)
        let chevron = subviews[1].sizeThatFits(.unspecified)
        let natural = text.width + spacing + chevron.width
        let total = min(natural, proposed ?? natural)
        let used = min(overlap, max(0, natural - total))
        let textWidth = total - chevron.width - spacing + used
        return Plan(
            size: CGSize(width: total, height: max(text.height, chevron.height)),
            text: CGSize(width: max(0, textWidth), height: text.height), chevron: chevron,
            chevronOffset: max(0, textWidth) + spacing - used
        )
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        plan(width: proposal.width, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let plan = plan(width: bounds.width, subviews)
        let textX = rightToLeft ? bounds.maxX - plan.text.width : bounds.minX
        let chevronX = rightToLeft ? bounds.maxX - plan.chevronOffset - plan.chevron.width : bounds.minX + plan.chevronOffset
        subviews[0].place(
            at: CGPoint(x: textX, y: bounds.midY - plan.text.height / 2), anchor: .topLeading,
            proposal: ProposedViewSize(width: plan.text.width, height: plan.text.height)
        )
        subviews[1].place(
            at: CGPoint(x: chevronX, y: bounds.midY - plan.chevron.height / 2), anchor: .topLeading,
            proposal: ProposedViewSize(plan.chevron)
        )
    }
}

/// The title's VoiceOver element: one header, "Title, agent" (the state line is `chat.header.state`).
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

/// Lays out its two children in the same box, the first (the invisible sizer) giving the box its size, the second centred in
/// it, like a `ZStack`, except that the vertical offset is a whole number of points. The row sits half the line's height
/// below the top while the chat is idle, a fraction of a pixel at most screens' scales; at a fractional offset the avatar,
/// the title and the chevron are rasterised differently idle than with a line under them (anti-aliasing: the chevron's
/// darkest pixels, and with them the width it is drawn at, change), though they have not moved by more than a hair. A whole
/// point is a whole pixel at every scale, so the row is drawn the same in every state.
private struct CentredInSizer: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizer = subviews[0].sizeThatFits(proposal)
        let content = subviews[1].sizeThatFits(proposal)
        return CGSize(width: max(sizer.width, content.width), height: max(sizer.height, content.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let fill = ProposedViewSize(bounds.size)
        subviews[0].place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: fill)
        let content = subviews[1].sizeThatFits(fill)
        subviews[1].place(
            at: CGPoint(x: bounds.midX, y: bounds.minY + ((bounds.height - content.height) / 2).rounded()), anchor: .top, proposal: fill
        )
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
    var isAgents: Bool {
        if case .agents = self { true } else { false }
    }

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
