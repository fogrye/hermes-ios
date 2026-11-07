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

/// An agent's skills: one switch each, grouped by category, with search.
struct AgentSkillsView: View {
    @Bindable var model: AgentPageViewModel
    @State private var query = ""

    var body: some View {
        content
            .navigationTitle("Skills")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search skills")
            .toast($model.toast)
            .accessibilityIdentifier("agent.skills.list")
    }

    @ViewBuilder private var content: some View {
        if let skills = model.skills {
            let groups = SkillGrouping.groups(skills, query: query)
            List {
                ForEach(groups) { group in
                    Section(group.title) {
                        ForEach(group.skills) { skill in
                            Toggle(isOn: Binding(
                                get: { model.isSkillEnabled(skill) },
                                set: { value in Task { await model.setSkill(skill, enabled: value) } }
                            )) {
                                VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                                    Text(skill.name)
                                    if !skill.description.isEmpty {
                                        Text(skill.description)
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                            .fadeTruncation()
                                            .lineLimit(2)
                                    }
                                }
                            }
                            .accessibilityIdentifier("skill.\(skill.name)")
                        }
                    }
                }
                if groups.isEmpty {
                    ContentUnavailableView.search(text: query).listRowBackground(Color.clear)
                }
            }
            .scrollDismissesKeyboard(.interactively)
        } else if model.hasLoaded {
            ContentUnavailableView("Couldn't load skills", systemImage: "wifi.exclamationmark")
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// An agent's toolsets: one switch each.
struct AgentToolsView: View {
    @Bindable var model: AgentPageViewModel

    var body: some View {
        content
            .navigationTitle("Tools")
            .navigationBarTitleDisplayMode(.inline)
            .toast($model.toast)
            .accessibilityIdentifier("agent.tools.list")
    }

    @ViewBuilder private var content: some View {
        if let toolsets = model.toolsets {
            List {
                Section {
                    ForEach(toolsets) { toolset in
                        Toggle(isOn: Binding(
                            get: { toolset.enabled },
                            set: { value in Task { await model.setToolset(toolset, enabled: value) } }
                        )) {
                            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                                Text(toolset.label)
                                if !toolset.description.isEmpty {
                                    Text(toolset.description)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .fadeTruncation()
                                        .lineLimit(2)
                                }
                            }
                        }
                        .accessibilityIdentifier("toolset.\(toolset.name)")
                    }
                } footer: {
                    Text("Switching a toolset off takes its tools away from this agent's chats.")
                }
            }
        } else if model.hasLoaded {
            ContentUnavailableView("Couldn't load tools", systemImage: "wifi.exclamationmark")
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
