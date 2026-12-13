import SwiftUI

/// The Graphite & Signal look of the grouped screens (settings, agent page, memory, schedules): ground behind, surface cards
/// on it, 13pt semibold secondary section headers, capsule actions.
extension View {
    /// The screen behind a grouped `Form` / `List`.
    func graphiteForm() -> some View {
        scrollContentBackground(.hidden).background(Theme.ground)
    }

    /// The card colour of a section's rows (apply to the `Section`).
    func graphiteCard() -> some View {
        listRowBackground(Theme.surface)
    }

    /// A technical value (model id, handle, file name, count, URL, version): SF Mono, tertiary ink.
    func graphiteMeta(_ style: Font.TextStyle = .subheadline) -> some View {
        font(Font.meta(style)).foregroundStyle(Theme.ink3)
    }
}

/// A section header: 13pt semibold, secondary ink, not uppercase.
struct GraphiteHeader: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Theme.ink2)
            .textCase(nil)
    }
}

/// Capsule buttons, at least 44pt tall. `signal` is the screen's one primary action (amber, dark label); `ink` an ink fill
/// with an inverted label; `fill` the quiet secondary.
struct GraphiteCapsuleStyle: ButtonStyle {
    enum Kind { case signal, ink, fill }
    let kind: Kind
    var height: CGFloat = 44
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: height)
            .padding(.horizontal, Theme.Spacing.m)
            .modifier(CapsuleLabel(kind: kind))
            .background(background, in: Capsule())
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Capsule())
    }

    private var background: Color {
        switch kind {
        case .signal: Theme.signal.opacity(isEnabled ? 1 : 0.4)
        case .ink: Theme.ink.opacity(isEnabled ? 1 : 0.4)
        case .fill: Theme.fill
        }
    }
}

private struct CapsuleLabel: ViewModifier {
    let kind: GraphiteCapsuleStyle.Kind

    func body(content: Content) -> some View {
        switch kind {
        case .signal: content.onAccentLabel()
        case .ink: content.foregroundStyle(Color(.systemBackground))
        case .fill: content.foregroundStyle(Theme.ink)
        }
    }
}

extension ButtonStyle where Self == GraphiteCapsuleStyle {
    static func graphite(_ kind: GraphiteCapsuleStyle.Kind, height: CGFloat = 44) -> GraphiteCapsuleStyle {
        GraphiteCapsuleStyle(kind: kind, height: height)
    }
}

// MARK: - Cards (the boards' grouped rows: hairline-bordered 16pt surface, 0.5pt dividers between rows)

/// A card of rows: surface fill, 1pt hairline border, 16pt corners, a 0.5pt hairline between its rows.
struct GraphiteCard<Content: View>: View {
    /// 16pt on grouped screens; the Workspace sheet's cards are 18pt.
    var radius: CGFloat = 16
    @ViewBuilder var content: Content
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { subviews in
                ForEach(Array(subviews.enumerated()), id: \.element.id) { index, subview in
                    if index > 0 { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
                    subview
                }
            }
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: radius))
        .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Theme.hairline, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: radius))
    }
}

/// A card with a 13pt semibold header above it and an optional 12pt footnote under it.
struct GraphiteGroup<Content: View>: View {
    var title: String?
    var footer: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title { GraphiteHeader(title).padding(.horizontal, 4) }
            GraphiteCard { content }
            if let footer {
                Text(footer).font(.footnote).lineSpacing(1).foregroundStyle(Theme.ink3).padding(.horizontal, 4)
            }
        }
    }
}

extension EnvironmentValues {
    /// The least height of a card row: 50pt, 46pt in a landscape Settings.
    @Entry var graphiteRowHeight: CGFloat = 50
}

extension EnvironmentValues {
    /// The horizontal padding of a `GraphiteToggleStyle` row: 14pt in a card of `GraphiteRow`s; 0 in a `List`, whose
    /// own row insets already place the label and the switch like every other row there.
    @Entry var graphiteToggleInset: CGFloat = 14
    /// The height the switch track claims in layout (it always draws 31pt). 31 in a card; in a `List` the system switch
    /// claims 22 (a 52pt row less the list's 15pt top and bottom insets), so the row is as tall as its neighbours.
    @Entry var graphiteToggleLayoutHeight: CGFloat = 31
}

extension View {
    /// The Graphite switch for a row of a `List` / `Form`: the list's default insets stay, so the label and the switch line
    /// up with the neighbouring rows, and the list (not the style) sets the row height.
    func graphiteListToggle() -> some View {
        toggleStyle(GraphiteToggleStyle())
            .environment(\.graphiteToggleInset, 0)
            .environment(\.graphiteRowHeight, 0)
            .environment(\.graphiteToggleLayoutHeight, 22)
    }
}

/// A card row: 16pt title, then whatever trails (value, switch, chevron); at least 50pt tall.
struct GraphiteRow<Trailing: View>: View {
    @Environment(\.graphiteRowHeight) private var rowHeight
    var title: String
    var titleColor: Color = Theme.ink
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            Text(title).font(.callout).foregroundStyle(titleColor).frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: rowHeight)
        .contentShape(Rectangle())
    }
}

/// The trailing chevron of a row that opens a page.
struct GraphiteChevron: View {
    var body: some View {
        Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.chevron)
    }
}

/// A row's trailing value: 15pt secondary ink, or 12pt SF Mono for technical values.
struct GraphiteValue: View {
    var text: String
    var mono = false

    var body: some View {
        if mono {
            Text(text).font(Font.meta(.caption)).foregroundStyle(Theme.ink2)
        } else {
            Text(text).font(.subheadline).foregroundStyle(Theme.ink2)
        }
    }
}

/// The boards' switch: 51 x 31, ink track with a dark knob when on, fill track with a grey knob when off.
struct GraphiteToggleStyle: ToggleStyle {
    @Environment(\.graphiteRowHeight) private var rowHeight
    @Environment(\.graphiteToggleInset) private var inset
    @Environment(\.graphiteToggleLayoutHeight) private var layoutHeight

    func makeBody(configuration: Configuration) -> some View {
        let on = configuration.isOn
        return HStack(spacing: 12) {
            configuration.label.font(.callout).foregroundStyle(Theme.ink).frame(maxWidth: .infinity, alignment: .leading)
            Capsule()
                .fill(on ? Theme.ink : Theme.toggleOff)
                .frame(width: 51, height: 31)
                .overlay(alignment: on ? .trailing : .leading) {
                    Circle()
                        .fill(on ? Theme.ground : Theme.ink2)
                        .frame(width: 27, height: 27)
                        .shadow(color: .black.opacity(0.3), radius: 2, y: 2)
                        .padding(2)
                }
                .animation(.snappy(duration: 0.2), value: on)
                .frame(height: layoutHeight)
        }
        .padding(.horizontal, inset)
        .frame(maxWidth: .infinity, minHeight: rowHeight)
        .contentShape(Rectangle())
        .onTapGesture { configuration.isOn.toggle() }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(on ? "1" : "0")
        .accessibilityAction { configuration.isOn.toggle() }
    }
}

nonisolated extension Theme {
    /// The track of a switch that is off (`#2E2E33` in dark).
    static var toggleOff: Color {
        dynamic(light: UIColor(red: 0.85, green: 0.85, blue: 0.84, alpha: 1), dark: UIColor(red: 0.18, green: 0.18, blue: 0.2, alpha: 1))
    }
}

nonisolated extension Theme {
    /// Destructive text on the dark surfaces (`#FF8A7F`), the usual danger red on light.
    static var dangerInk: Color {
        dynamic(light: UIColor(red: 0.769, green: 0.157, blue: 0.11, alpha: 1), dark: UIColor(red: 1, green: 0.541, blue: 0.498, alpha: 1))
    }
}

nonisolated extension Theme {
    /// The "Last run: Failed" tile: a red-tinted surface and its border (`#1F1514` / `#4A2622` in dark).
    static var failedTile: Color {
        dynamic(light: 0xFFF1EF, dark: 0x1F1514)
    }

    static var failedTileBorder: Color {
        dynamic(light: 0xF5C9C4, dark: 0x4A2622)
    }
}

nonisolated extension Theme {
    /// The selected segment of a `GraphiteSegmented` (`#2E2E33` in dark, white on light).
    static var segmentSelected: Color {
        dynamic(light: 0xFFFFFF, dark: 0x2E2E33)
    }
}

/// The boards' segmented control: a `fill` track, the selected segment raised on it. The raised thumb is one shape that
/// slides to the newly selected segment (as the system control does), not a fade between segments.
struct GraphiteSegmented<ID: Hashable>: View {
    var items: [(id: ID, title: String)]
    @Binding var selection: ID
    var fontSize: CGFloat = 14
    var trackRadius: CGFloat = 12
    var thumbRadius: CGFloat = 9
    var identifier = ""

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.id) { item in
                let selected = item.id == selection
                Button { selection = item.id } label: {
                    Text(item.title)
                        .font(.system(size: fontSize, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Theme.ink : Theme.ink2)
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(identifier.isEmpty ? "" : "\(identifier).\(item.id)")
            }
        }
        .background { thumbView }
        .padding(3)
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: trackRadius))
        .animation(.snappy(duration: 0.25), value: selection)
    }

    /// One thumb behind the labels, offset to the selected segment so a change slides it (segments share the width equally).
    private var thumbView: some View {
        GeometryReader { geo in
            if let index = items.firstIndex(where: { $0.id == selection }) {
                let width = geo.size.width / CGFloat(items.count)
                RoundedRectangle(cornerRadius: thumbRadius).fill(Theme.segmentSelected)
                    .shadow(color: .black.opacity(0.12), radius: 1.5, y: 1)
                    .frame(width: width, height: geo.size.height)
                    .offset(x: width * CGFloat(index))
            }
        }
    }
}

nonisolated extension Theme {
    /// The row chevron: `#8B8B93` in dark, `#A3A3AB` on light.
    static var chevron: Color {
        dynamic(light: 0xA3A3AB, dark: 0x8B8B93)
    }
}

// MARK: - Sheets (the boards' New Group Chat, Repositories, Worktree, Rename sheets)

nonisolated extension Theme {
    /// The ring of an unpicked check circle (`#A3A3AB` on light, `#5A5A62` in dark).
    static var checkRing: Color {
        dynamic(light: 0xA3A3AB, dark: 0x5A5A62)
    }
}

/// A card holding one text field (16pt, 50pt tall), as the boards' name fields.
struct GraphiteFieldCard<Content: View>: View {
    var height: CGFloat = 50
    @ViewBuilder var content: Content

    var body: some View {
        GraphiteCard {
            content
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
        }
    }
}

/// The boards' pick circle: 22pt, ink disc with a ground tick when picked, a ring when not.
struct GraphiteCheck: View {
    var isOn: Bool
    var size: CGFloat = 22

    var body: some View {
        ZStack {
            if isOn {
                Circle().fill(Theme.ink)
                Image(systemName: "checkmark").font(.system(size: size * 0.45, weight: .heavy)).foregroundStyle(Theme.ground)
            } else {
                Circle().strokeBorder(Theme.checkRing, lineWidth: 1.6)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A mono path whose head fades out at the left and whose last component stays whole (the boards' "path with a middle fade").
struct GraphitePath: View {
    var path: String
    var style: Font.TextStyle = .caption
    var color: Color = Theme.ink3

    var body: some View {
        let split = Self.split(path)
        HStack(spacing: 0) {
            Text(split.head).lineLimit(1).fadeTruncation()
            Text(split.tail).lineLimit(1).fixedSize().layoutPriority(1)
        }
        .font(Font.meta(style)).foregroundStyle(color)
        .accessibilityElement(children: .ignore).accessibilityLabel(path)
    }

    /// `~/a/b/c` becomes `~/a/b/` and `c`.
    static func split(_ path: String) -> (head: String, tail: String) {
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        guard let slash = trimmed.lastIndex(of: "/"), trimmed.distance(from: trimmed.startIndex, to: slash) > 0 else { return ("", path) }
        return (String(trimmed[...slash]), String(trimmed[trimmed.index(after: slash)...]))
    }
}

/// An icon and a title on one line with an explicit gap (the system `Label` spacing is wider than the boards').
struct GraphiteInlineLabel: LabelStyle {
    var spacing: CGFloat = 6

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: spacing) {
            configuration.icon
            configuration.title
        }
    }
}

/// A sheet's confirming action as the boards draw it: a text capsule in ink (a `#F2F2F3` capsule with dark text in dark).
struct GraphiteSheetAction: View {
    var title: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.body.weight(.semibold)).foregroundStyle(Theme.ground)
        }
        .buttonStyle(.glassProminent)
        .tint(Theme.ink)
    }
}

// MARK: - Bar title with a mono line, sheet capsules

/// The inline bar title of the sub-pages: 17pt semibold, and under it an 11pt SF Mono line ("12 of 31 on", "SOUL.md · edited").
/// Put it in a `.principal` toolbar item. `placeholder` draws the line redacted (the value is still on its way).
struct GraphiteTitle: View {
    var title: String
    var subtitle: String
    var placeholder = false

    var body: some View {
        VStack(spacing: 1) {
            Text(title).font(.headline).foregroundStyle(Theme.ink)
            Text(subtitle)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(Theme.ink3)
                .redacted(reason: placeholder ? .placeholder : [])
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// A sheet's Save / Create button (put on the toolbar `Button`): an ink capsule, `#F2F2F3` in dark, no amber.
    func graphiteSaveCapsule() -> some View {
        buttonStyle(.borderedProminent)
            .tint(Theme.ink)
            .foregroundStyle(Color(.systemBackground))
    }
}
