import SwiftUI

/// Every shortcut the app answers to, in one place: the menu commands (which the system lists when ⌘ is held) and the
/// shortcut sheet are both built from this.
nonisolated enum AppShortcut: CaseIterable, Identifiable {
    case newChat, newChatWithAgent, searchChats, findChats
    case tabChats, tabBots, tabSchedules, tabSettings
    case closeChat, stop, regenerate, send
    case settings, showShortcuts

    var id: Self { self }

    var title: String {
        switch self {
        case .newChat: "New Chat"
        case .newChatWithAgent: "New Chat with Agent…"
        case .searchChats: "Search Chats"
        case .findChats: "Find in Chats"
        case .tabChats: "Chats"
        case .tabBots: "Bots"
        case .tabSchedules: "Schedules"
        case .tabSettings: "Settings"
        case .closeChat: "Close Chat"
        case .stop: "Stop Reply"
        case .regenerate: "Regenerate Last Reply"
        case .send: "Send Message"
        case .settings: "Settings…"
        case .showShortcuts: "Keyboard Shortcuts"
        }
    }

    var key: KeyEquivalent {
        switch self {
        case .newChat, .newChatWithAgent: "n"
        case .searchChats: "k"
        case .findChats: "f"
        case .tabChats: "1"
        case .tabBots: "2"
        case .tabSchedules: "3"
        case .tabSettings: "4"
        case .closeChat: "w"
        case .stop: "."
        case .regenerate: "r"
        case .send: .return
        case .settings: ","
        case .showShortcuts: "/"
        }
    }

    var modifiers: EventModifiers {
        self == .newChatWithAgent ? [.command, .shift] : .command
    }

    var group: Group {
        switch self {
        case .newChat, .newChatWithAgent, .searchChats, .findChats: .chats
        case .tabChats, .tabBots, .tabSchedules, .tabSettings: .navigation
        case .closeChat, .stop, .regenerate, .send: .chat
        case .settings, .showShortcuts: .app
        }
    }

    enum Group: String, CaseIterable, Identifiable {
        case chats = "Chats", navigation = "Go to", chat = "In a chat", app = "App"
        var id: String { rawValue }
    }

    /// The chord as shown in the list (⇧⌘N).
    var chord: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text + (key == .return ? "↩" : String(key.character).uppercased())
    }
}

/// Keys that belong to the composer or the screen rather than a menu command; they are listed in the sheet for discovery.
nonisolated struct ExtraShortcut: Identifiable {
    let chord: String
    let title: String
    var id: String { chord + title }

    static let composer: [Self] = [
        Self(chord: "↩", title: "Send (or new line, see Settings › Return Key)"),
        Self(chord: "⇧↩", title: "New line"),
        Self(chord: "↑", title: "Recall the last message you sent"),
    ]
}

/// What the Chats / Bots / Schedules / Settings shell offers the menu commands. Published as a scene value by `MainTabView`.
/// A class on purpose: the scene value must keep one identity. A struct of fresh closures differs on every body pass, and
/// publishing it re-invalidates the publisher's own subtree (an endless layout and body loop on iOS 26). The owner installs
/// the closures once, when it appears.
final class ShellKeyActions {
    var newChat: () -> Void = {}
    var newChatWithAgent: () -> Void = {}
    var searchChats: () -> Void = {}
    var select: (AppTab) -> Void = { _ in }
    var showShortcuts: () -> Void = {}
}

/// What an open chat offers the menu commands. Published as a scene value by `ChatView`; absent when no chat is open.
/// Same identity rule as `ShellKeyActions`.
final class ChatKeyActions {
    var close: () -> Void = {}
    var stop: () -> Void = {}
    var regenerate: () -> Void = {}
    var send: () -> Void = {}
}

extension FocusedValues {
    @Entry var shellKeys: ShellKeyActions?
    @Entry var chatKeys: ChatKeyActions?
}

/// The menu bar / ⌘-key discoverability list. A command whose screen is not showing is disabled.
struct KeyboardCommands: Commands {
    @FocusedValue(\.shellKeys) private var shell
    @FocusedValue(\.chatKeys) private var chat

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            item(.newChat) { shell?.newChat() }.disabled(shell == nil)
            item(.newChatWithAgent) { shell?.newChatWithAgent() }.disabled(shell == nil)
            item(.searchChats) { shell?.searchChats() }.disabled(shell == nil)
            item(.findChats) { shell?.searchChats() }.disabled(shell == nil)
        }
        CommandGroup(replacing: .saveItem) {
            item(.closeChat) { chat?.close() }.disabled(chat == nil)
        }
        CommandGroup(replacing: .appSettings) {
            item(.settings) { shell?.select(.settings) }.disabled(shell == nil)
        }
        CommandMenu("Go") {
            item(.tabChats) { shell?.select(.chats) }.disabled(shell == nil)
            item(.tabBots) { shell?.select(.bots) }.disabled(shell == nil)
            item(.tabSchedules) { shell?.select(.scheduled) }.disabled(shell == nil)
            item(.tabSettings) { shell?.select(.settings) }.disabled(shell == nil)
        }
        CommandMenu("Chat") {
            item(.send) { chat?.send() }.disabled(chat == nil)
            item(.stop) { chat?.stop() }.disabled(chat == nil)
            item(.regenerate) { chat?.regenerate() }.disabled(chat == nil)
        }
        CommandGroup(replacing: .help) {
            item(.showShortcuts) { shell?.showShortcuts() }.disabled(shell == nil)
        }
    }

    private func item(_ shortcut: AppShortcut, action: @escaping () -> Void) -> some View {
        Button(shortcut.title, action: action).keyboardShortcut(shortcut.key, modifiers: shortcut.modifiers)
    }
}

/// ⌘/ : every shortcut, grouped, each chord on a keycap.
struct ShortcutListView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    ForEach(AppShortcut.Group.allCases.filter { $0 != .app }) { group in
                        GraphiteGroup(title: group.rawValue) {
                            ForEach(AppShortcut.allCases.filter { $0.group == group }) { shortcut in
                                row(shortcut.chord, shortcut.title)
                            }
                        }
                    }
                    GraphiteGroup(title: "Message field") {
                        ForEach(ExtraShortcut.composer) { row($0.chord, $0.title) }
                    }
                }
                .frame(maxWidth: Theme.Layout.columnWidth)
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.top, Theme.Spacing.xs)
                .padding(.bottom, Theme.Spacing.xl)
                .frame(maxWidth: .infinity)
            }
            .background(Theme.ground)
            .navigationTitle("Keyboard Shortcuts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) { dismiss() } label: { Label("Done", systemImage: "checkmark") }
                        .tint(Theme.ink)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("shortcuts.done")
                }
            }
        }
        .accessibilityIdentifier("shortcuts.list")
    }

    private func row(_ chord: String, _ title: String) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
            Keycap(chord: chord)
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}

/// A chord on a key: SF Mono 13, fill, hairline border with a thicker bottom edge, 7pt corners.
private struct Keycap: View {
    let chord: String

    var body: some View {
        Text(chord)
            .font(Font.meta(.footnote))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: 7).fill(Theme.hairline).offset(y: 1)
                    RoundedRectangle(cornerRadius: 7).fill(Theme.fill)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.hairline, lineWidth: 1))
            .padding(.bottom, 1)
            .fixedSize()
    }
}
