import HermesCore
import SwiftUI

/// Skills grouped by category for the list: sorted, filtered by a search over name, category and description.
nonisolated enum SkillGrouping {
    struct Group: Identifiable, Equatable {
        var category: String
        var skills: [SkillInfo]
        var id: String { category }

        /// "software-development" → "Software Development"; skills without a category are "Other".
        var title: String {
            category.isEmpty
                ? "Other"
                : category.split(whereSeparator: { $0 == "-" || $0 == "_" }).map { $0.capitalized }.joined(separator: " ")
        }
    }

    static func groups(_ skills: [SkillInfo], query: String = "") -> [Group] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = needle.isEmpty ? skills : skills.filter { skill in
            [skill.name, skill.category, skill.description].contains { $0.localizedCaseInsensitiveContains(needle) }
        }
        let grouped = Dictionary(grouping: matching, by: \.category)
        return grouped.keys
            .sorted { lhs, rhs in
                if lhs.isEmpty != rhs.isEmpty { return !lhs.isEmpty }
                return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
            }
            .map { category in
                let skills = (grouped[category] ?? []).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                return Group(category: category, skills: skills)
            }
    }
}

/// The board's switch: 51 x 31, an ink track with a dark knob when on; off, an `#E6E6E3` track with a white knob (light) or
/// `#2E2E33` with a grey one (dark).
private struct SkillSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        let on = configuration.isOn
        return HStack(spacing: 12) {
            configuration.label.frame(maxWidth: .infinity, alignment: .leading)
            Capsule()
                .fill(on ? Theme.ink : Theme.switchOffTrack)
                .frame(width: 51, height: 31)
                .overlay(alignment: on ? .trailing : .leading) {
                    Circle()
                        .fill(on ? Theme.ground : Theme.switchOffKnob)
                        .frame(width: 27, height: 27)
                        .shadow(color: .black.opacity(0.25), radius: 2, y: 2)
                        .padding(2)
                }
                .animation(.snappy(duration: 0.2), value: on)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 64)
        .contentShape(Rectangle())
        .onTapGesture { configuration.isOn.toggle() }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(on ? "1" : "0")
        .accessibilityAction { configuration.isOn.toggle() }
    }
}

private extension Theme {
    nonisolated static var switchOffTrack: Color {
        Color(uiColor: UIColor {
            $0.userInterfaceStyle == .dark
                ? UIColor(red: 0.18, green: 0.18, blue: 0.2, alpha: 1) : UIColor(red: 0.902, green: 0.902, blue: 0.89, alpha: 1)
        })
    }

    nonisolated static var switchOffKnob: Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.639, green: 0.639, blue: 0.671, alpha: 1) : .white })
    }
}

/// What a switch row says: the name (mono for skills) and up to two lines of what it does.
private struct SwitchRowLabel: View {
    let title: String
    let detail: String
    var mono = false

    /// The server's labels start with an emoji; the mouse (text-presentation, no colour glyph) draws blank and breaks the fade, so it is split off and drawn as a symbol.
    @ViewBuilder private var titleView: some View {
        let font = mono ? Font.meta(.subheadline) : Font.callout
        if let first = title.first, first.unicodeScalars.first?.value == 0x1F5B1 {
            HStack(spacing: 6) {
                Image(systemName: "computermouse").font(font).foregroundStyle(Theme.ink2)
                Text(title.dropFirst().trimmingCharacters(in: .whitespaces)).font(font).foregroundStyle(Theme.ink)
                    .fadeTruncation().lineLimit(1)
            }
        } else {
            Text(title).font(font).foregroundStyle(Theme.ink).fadeTruncation().lineLimit(1)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            titleView
            if !detail.isEmpty {
                Text(detail).font(.footnote).foregroundStyle(Theme.ink2).fadeTruncation().lineLimit(2)
            }
        }
    }
}

/// The screen of the skills and tools lists: ground, 16pt side margins, content scrolling under the bar.
private struct SwitchScreen<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            content.padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 24)
        }
        .background(Theme.ground)
    }
}

/// An agent's skills: one switch each, grouped by category, with search.
struct AgentSkillsView: View {
    @Bindable var model: AgentPageViewModel
    @State private var query = ""

    var body: some View {
        content
            .navigationTitle("Skills")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    GraphiteTitle(
                        title: "Skills",
                        subtitle: model.skills.map { "\(model.enabledSkillCount ?? 0) of \($0.count) on" } ?? "12 of 31 on",
                        placeholder: model.skills == nil
                    )
                }
            }
            .fitsTitleView()
            .toast($model.toast)
            .accessibilityIdentifier("agent.skills.list")
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink3)
            TextField("Search skills", text: $query)
                .font(.body)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("skills.search")
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 40)
        .background(Theme.fill, in: Capsule())
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    @ViewBuilder private var content: some View {
        if let skills = model.skills {
            let groups = SkillGrouping.groups(skills, query: query)
            SwitchScreen {
                LazyVStack(spacing: 20) {
                    ForEach(groups) { group in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                GraphiteHeader(group.title)
                                Spacer(minLength: 8)
                                Text("\(group.skills.count { model.isSkillEnabled($0) }) of \(group.skills.count)")
                                    .font(Font.meta(.caption)).foregroundStyle(Theme.ink3)
                            }
                            .padding(.horizontal, 4)
                            GraphiteCard {
                                ForEach(group.skills) { skill in
                                    Toggle(isOn: Binding(
                                        get: { model.isSkillEnabled(skill) },
                                        set: { value in Task { await model.setSkill(skill, enabled: value) } }
                                    )) {
                                        SwitchRowLabel(title: skill.name, detail: skill.description, mono: true)
                                    }
                                    .toggleStyle(SkillSwitchStyle())
                                    .accessibilityIdentifier("skill.\(skill.name)")
                                }
                            }
                        }
                    }
                    if groups.isEmpty {
                        ContentUnavailableView.search(text: query)
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) { searchField }
            .scrollDismissesKeyboard(.interactively)
        } else if model.hasLoaded {
            ContentUnavailableView("Couldn't load skills", systemImage: "wifi.exclamationmark")
        } else {
            SwitchScreen {
                VStack(spacing: 20) {
                    ForEach(["Creative", "Research", "Software Development"], id: \.self) { title in
                        VStack(alignment: .leading, spacing: 6) {
                            GraphiteHeader(title).padding(.horizontal, 4)
                            PlaceholderCard(mono: true)
                        }
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) { searchField }
            .redacted(reason: .placeholder)
            .scrollDisabled(true)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// An agent's toolsets: one switch each, in one card, with a footer.
struct AgentToolsView: View {
    @Bindable var model: AgentPageViewModel

    var body: some View {
        content
            .navigationTitle("Tools")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    GraphiteTitle(
                        title: "Tools",
                        subtitle: model.toolsets.map { "\($0.filter(\.enabled).count) of \($0.count) on" } ?? "5 of 8 on",
                        placeholder: model.toolsets == nil
                    )
                }
            }
            .fitsTitleView()
            .toast($model.toast)
            .accessibilityIdentifier("agent.tools.list")
    }

    @ViewBuilder private var content: some View {
        if let toolsets = model.toolsets {
            SwitchScreen {
                VStack(alignment: .leading, spacing: 6) {
                    GraphiteCard {
                        ForEach(toolsets) { toolset in
                            Toggle(isOn: Binding(
                                get: { toolset.enabled },
                                set: { value in Task { await model.setToolset(toolset, enabled: value) } }
                            )) {
                                SwitchRowLabel(title: toolset.label, detail: toolset.description)
                            }
                            .toggleStyle(SkillSwitchStyle())
                            .accessibilityIdentifier("toolset.\(toolset.name)")
                        }
                    }
                    Text("Used by new chats with \(model.title). A chat that is running keeps the tools it started with.")
                        .font(.footnote).foregroundStyle(Theme.ink3).padding(.horizontal, 4)
                }
            }
        } else if model.hasLoaded {
            ContentUnavailableView("Couldn't load tools", systemImage: "wifi.exclamationmark")
        } else {
            SwitchScreen { PlaceholderCard(mono: false) }
                .redacted(reason: .placeholder)
                .scrollDisabled(true)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// A card of sample switch rows for the lists until they have loaded (same rows, same height, redacted by the caller).
private struct PlaceholderCard: View {
    let mono: Bool

    private static let rows = [
        ("Web search", "Look things up on the web and read the pages that come back"),
        ("Code execution", "Run short scripts in a sandbox and use their output"),
        ("File editing", "Read, create and change files in the working folder"),
    ]

    var body: some View {
        GraphiteCard {
            ForEach(Array(Self.rows.enumerated()), id: \.offset) { index, row in
                Toggle(isOn: .constant(index.isMultiple(of: 2))) {
                    SwitchRowLabel(title: row.0, detail: row.1, mono: mono)
                }
                .toggleStyle(SkillSwitchStyle())
            }
        }
    }
}
