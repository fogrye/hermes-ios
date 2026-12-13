import HermesCore
import SwiftUI
import UIKit

/// One agent's memory: both built-in files as lists of entries with their budgets, the switches that load them into
/// chats, the external provider and Clear. Tap an entry to edit it; swipe to delete.
struct MemoryView: View {
    @Bindable var model: MemoryViewModel
    let agentTitle: String
    /// The file the segmented control shows.
    @State private var file: MemoryFile = .memory

    var body: some View {
        List {
            switch model.loadState {
            case .failed(let message) where !model.hasLoaded:
                Section {
                    ContentUnavailableView {
                        Label("Memory unavailable", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Try Again") { Task { await model.load() } }
                            .accessibilityIdentifier("memory.retry")
                    }
                    .listRowBackground(Color.clear)
                }
            case _ where !model.hasLoaded:
                skeleton
            default:
                content
            }
        }
        .graphiteForm()
        .navigationTitle("Memory")
        .navigationSubtitle(agentTitle)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $model.query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search memory")
        .task { await model.revalidate() }
        .refreshable { await model.reload() }
        .animation(.easeOut(duration: 0.2), value: model.hasLoaded)
        .toast($model.toast)
        .confirmationDialog(
            "Delete this memory?",
            isPresented: Binding(get: { model.pendingDeletion != nil }, set: { if !$0 { model.pendingDeletion = nil } }),
            titleVisibility: .visible,
            presenting: model.pendingDeletion
        ) { _ in
            Button("Delete Memory", role: .destructive) { Task { await model.confirmDelete() } }
                .accessibilityIdentifier("memory.delete.confirm")
        } message: { entry in
            Text("\"\(entry.title)\" is removed from \(agentTitle)'s memory. This can't be undone.")
        }
        .confirmationDialog(
            "Clear \(model.pendingReset?.fileName ?? "memory")?",
            isPresented: Binding(get: { model.pendingReset != nil }, set: { if !$0 { model.pendingReset = nil } }),
            titleVisibility: .visible,
            presenting: model.pendingReset
        ) { _ in
            Button("Clear", role: .destructive) { Task { await model.confirmReset() } }
                .accessibilityIdentifier("memory.clear.confirm")
        } message: { file in
            Text("Every entry of \(file.title.lowercased()) is removed from \(agentTitle)'s memory. This can't be undone.")
        }
        .accessibilityIdentifier("memory.view")
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if model.isSearching {
            if model.hasMatches {
                ForEach(MemoryFile.allCases) { file in
                    if !model.visibleEntries(in: file).isEmpty { entrySection(file, searching: true) }
                }
            } else {
                Section { ContentUnavailableView.search(text: model.query).listRowBackground(Color.clear) }
            }
        } else {
            filePicker
            budgetSection(model.usage(of: file), file: file)
            entrySection(file, searching: false)
            switchesSection
            providerSection
            if model.settings?.writeApproval == true { approvalSection }
            clearSection
        }
    }

    private func entrySection(_ file: MemoryFile, searching: Bool) -> some View {
        let entries = model.visibleEntries(in: file)
        return Section {
            if entries.isEmpty {
                Text(emptyText(file))
                    .font(.subheadline)
                    .foregroundStyle(Theme.ink2)
                    .accessibilityIdentifier("memory.empty.\(file.rawValue)")
            }
            ForEach(entries) { entry in
                NavigationLink {
                    MemoryEntryEditorHost(model: model, entry: entry, agentTitle: agentTitle)
                } label: {
                    MemoryEntryRow(entry: entry)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) { model.requestDelete(entry) } label: { Label("Delete", systemImage: "trash") }
                        .accessibilityIdentifier("memory.entry.delete")
                }
                .contextMenu {
                    Button { UIPasteboard.general.string = entry.text } label: { Label("Copy", systemImage: "doc.on.doc") }
                    Button(role: .destructive) { model.requestDelete(entry) } label: { Label("Delete", systemImage: "trash") }
                }
                .accessibilityIdentifier("memory.entry.\(file.rawValue)")
            }
        } header: {
            if searching { GraphiteHeader(file.title) }
        } footer: {
            if !searching { Text(file.summary) }
        }
        .graphiteCard()
        .accessibilityIdentifier("memory.section.\(file.rawValue)")
    }

    private func emptyText(_ file: MemoryFile) -> String {
        file == .memory
            ? "Nothing saved yet. Ask \(agentTitle) to remember something."
            : "Nothing saved about you yet."
    }

    /// Agent Notes | About You.
    private var filePicker: some View {
        Section {
            Picker("File", selection: $file) {
                ForEach(MemoryFile.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("memory.files")
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
        .listSectionSpacing(Theme.Spacing.m)
    }

    /// "MEMORY.md  1,412 of 2,200 characters" and the bar, above the card of entries.
    private func budgetSection(_ usage: MemoryUsage, file: MemoryFile) -> some View {
        Section {
            MemoryBudgetRow(usage: usage, file: file)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: Theme.Spacing.xs, bottom: 0, trailing: Theme.Spacing.xs))
        }
        .listSectionSpacing(Theme.Spacing.s)
    }

    private var switchesSection: some View {
        Section {
            ForEach(MemoryFile.allCases) { file in
                Toggle(
                    file.title,
                    isOn: Binding(get: { model.isEnabled(file) }, set: { on in Task { await model.setEnabled(file, on) } })
                )
                .graphiteListToggle()
                .disabled(model.settings == nil)
                .accessibilityIdentifier("memory.switch.\(file.rawValue)")
            }
        } header: {
            GraphiteHeader("Use in Chats")
        } footer: {
            Text("Files that are off stay saved but aren't used in chats.")
        }
        .graphiteCard()
    }

    private var providerSection: some View {
        Section {
            NavigationLink {
                MemoryProvidersView(model: model)
            } label: {
                LabeledContent("Provider") {
                    HStack(spacing: Theme.Spacing.s) {
                        if let readiness = model.providerReadiness, readiness != .ready {
                            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                        }
                        Text(model.providerTitle).graphiteMeta(.body)
                    }
                }
            }
            .accessibilityIdentifier("memory.provider")
        } header: {
            GraphiteHeader("Memory Provider")
        }
        .graphiteCard()
    }

    private var approvalSection: some View {
        Section {
            Label {
                Text("New memories wait for your approval. Review them in a chat with /memory pending.")
                    .font(.subheadline)
            } icon: {
                Image(systemName: "hand.raised").foregroundStyle(Theme.ink2)
            }
        }
        .graphiteCard()
        .accessibilityIdentifier("memory.approval")
    }

    private var clearSection: some View {
        Section {
            ForEach(MemoryFile.allCases) { file in
                Button("Clear \(file.title)…", role: .destructive) { model.requestReset(file) }
                    .disabled(model.entries(in: file).isEmpty || model.isResetting)
                    .accessibilityIdentifier("memory.clear.\(file.rawValue)")
            }
        }
        .graphiteCard()
    }

    /// The screen as it looks with a few entries per file, until the first answer: the real budget and entry rows with
    /// sample text, then the sections that do not depend on the answer, so nothing is inserted above what the reader sees.
    @ViewBuilder private var skeleton: some View {
        filePicker
        budgetSection(MemoryUsage(used: 1480, limit: file == .memory ? 2200 : 1375), file: file)
            .redacted(reason: .placeholder)
        Section {
            ForEach(Array(Self.samples(for: file).enumerated()), id: \.offset) { index, text in
                NavigationLink {
                    EmptyView()
                } label: {
                    MemoryEntryRow(entry: MemoryEntry(id: "placeholder-\(file.rawValue)-\(index)", file: file, fingerprint: "", text: text))
                }
            }
        } footer: {
            Text(file.summary)
        }
        .graphiteCard()
        .redacted(reason: .placeholder)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        switchesSection
        providerSection
        clearSection
    }

    private static func samples(for file: MemoryFile) -> [String] {
        switch file {
        case .memory:
            [
                "Home server is called atlas\nRuns Debian 12 and lives in the closet next to the router",
                "Prefers metric units\nTemperatures in Celsius, distances in kilometres",
                "Ships releases on Thursdays\nAvoid Friday merges and anything that needs a migration",
            ]
        case .user:
            [
                "Lives in Lisbon\nWorks in the Europe/Lisbon timezone",
                "Likes short answers first\nDetails on request",
            ]
        }
    }
}

/// One entry in a list: its first line, then what follows.
private struct MemoryEntryRow: View {
    let entry: MemoryEntry

    var body: some View {
        Text(entry.text)
            .font(.subheadline)
            .fadeTruncation()
            .lineLimit(2)
            .padding(.vertical, Theme.Spacing.xxs)
            .accessibilityElement(children: .combine)
    }
}

/// How full a file's character budget is: the file name, "1,412 of 2,200 characters", and a 6 pt bar.
private struct MemoryBudgetRow: View {
    let usage: MemoryUsage
    let file: MemoryFile

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs + 2) {
            HStack {
                Text(file.fileName).font(.footnote).foregroundStyle(Theme.ink2)
                Spacer(minLength: Theme.Spacing.s)
                Text("\(usage.used.formatted()) of \(usage.limit.formatted()) characters").graphiteMeta(.caption)
            }
            Capsule().fill(Theme.hairline)
                .frame(height: 6)
                .overlay(alignment: .leading) {
                    GeometryReader { proxy in
                        Capsule()
                            .fill(usage.isFull ? Color.red : usage.isNearlyFull ? Color.orange : Theme.ink)
                            .frame(width: proxy.size.width * min(max(usage.fraction, 0), 1))
                    }
                }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(file.title) budget")
        .accessibilityValue("\(usage.used) of \(usage.limit) characters used")
        .accessibilityIdentifier("memory.budget.\(file.rawValue)")
    }
}
