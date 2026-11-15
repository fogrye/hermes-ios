import Testing
@testable import Hermes

@Suite("Chat menus")
struct ChatMenuTests {
    private func inputs(
        bot: Bool = false,
        files: Bool = true,
        goal: Bool = false,
        undo: Bool = true,
        gauge: Bool = false,
        manage: Bool = true,
        pinned: Bool = false,
        move: Bool = true
    ) -> ChatHeaderMenu.Inputs {
        ChatHeaderMenu.Inputs(
            isBot: bot, canBrowseFiles: files, hasGoal: goal, canUndo: undo, hasContextGauge: gauge, canManageSession: manage,
            isPinned: pinned, canMove: move
        )
    }

    @Test("a stored chat with no gauge or goal yet: five rows and the Chat submenu, Delete last in it")
    func fullMenu() {
        let menu = ChatHeaderMenu(inputs())
        #expect(menu.entries == [.files, .artifacts, .setGoal, .undoLastTurn, .contextUsage])
        #expect(menu.chat == [.pin(isPinned: false), .rename, .moveToProject, .delete])
        #expect(menu.topLevelCount == 6)
    }

    @Test("the gauge opens the context sheet, the capsule opens the goal: neither is repeated in the menu")
    func duplicatesLeftOut() {
        let menu = ChatHeaderMenu(inputs(goal: true, gauge: true))
        #expect(!menu.entries.contains(.contextUsage) && !menu.entries.contains(.setGoal))
        #expect(menu.entries == [.files, .artifacts, .undoLastTurn])
    }

    @Test("an entry that would do nothing is left out rather than dimmed")
    func hiddenNotDisabled() {
        let menu = ChatHeaderMenu(inputs(files: false, undo: false, move: false))
        #expect(menu.entries == [.artifacts, .setGoal, .contextUsage])
        #expect(menu.chat == [.pin(isPinned: false), .rename, .delete])
    }

    @Test("a pinned chat offers Unpin")
    func pinToggles() {
        #expect(ChatHeaderMenu(inputs(pinned: true)).chat.first == .pin(isPinned: true))
        #expect(ChatMenuEntry.pin(isPinned: true).title == "Unpin" && ChatMenuEntry.pin(isPinned: false).title == "Pin")
    }

    @Test("a Bot Chat leads with its agent's settings and has no Chat submenu (the Bots tab manages it)")
    func botChat() {
        let menu = ChatHeaderMenu(inputs(bot: true, manage: false))
        #expect(menu.entries.first == .agentSettings)
        #expect(menu.chat.isEmpty)
        #expect(menu.topLevelCount == menu.entries.count)
    }

    @Test("Branch and Compress live where they are used: under the newest reply and in the context sheet")
    func movedEntriesAreNotListed() {
        let titles = ChatHeaderMenu(inputs()).entries.map(\.title) + ChatHeaderMenu(inputs()).chat.map(\.title)
        #expect(!titles.contains { $0.contains("Branch") || $0.contains("Compress") })
    }

    @Test("whatever the state, the menu stays short and only Delete is destructive, and last")
    func shortAndSafe() {
        for bits in 0..<256 {
            func bit(_ index: Int) -> Bool { bits & (1 << index) != 0 }
            let menu = ChatHeaderMenu(
                inputs(
                    bot: bit(0), files: bit(1), goal: bit(2), undo: bit(3), gauge: bit(4), manage: bit(5), pinned: bit(6), move: bit(7)
                )
            )
            #expect(menu.topLevelCount <= 7, "bits \(bits): \(menu.topLevelCount) rows")
            #expect(menu.entries.allSatisfy { !$0.isDestructive })
            if let last = menu.chat.last { #expect(last.isDestructive) }
            #expect(menu.chat.filter(\.isDestructive).count == (menu.chat.isEmpty ? 0 : 1))
            #expect(Set(menu.entries + menu.chat).count == menu.entries.count + menu.chat.count, "no entry twice")
            #expect(Set((menu.entries + menu.chat).map(\.identifier)).count == menu.entries.count + menu.chat.count)
        }
    }

    @Test("every entry has its own symbol and title, so a menu reads at a glance")
    func distinctVocabulary() {
        let all: [ChatMenuEntry] = [
            .agentSettings, .files, .artifacts, .setGoal, .undoLastTurn, .contextUsage, .pin(isPinned: false), .markUnread(isUnread: false),
            .rename, .moveToProject, .archive, .delete,
        ]
        #expect(Set(all.map(\.symbol)).count == all.count)
        #expect(Set(all.map(\.title)).count == all.count)
        #expect(Set(all.map(\.identifier)).count == all.count)
    }

    @Test("a Chats row offers six verbs at most, in the chat menu's words, Delete last")
    func chatsRow() {
        let menu = SessionRowMenu(isPinned: false, isUnread: false, canMove: true)
        #expect(menu.entries == [.pin(isPinned: false), .rename, .moveToProject, .markUnread(isUnread: false), .archive, .delete])
        #expect(menu.entries.map(\.title) == ["Pin", "Rename…", "Move to Project…", "Mark as Unread", "Archive", "Delete"])

        let read = SessionRowMenu(isPinned: true, isUnread: true, canMove: false)
        #expect(read.entries == [.pin(isPinned: true), .rename, .markUnread(isUnread: true), .archive, .delete])
        #expect(read.entries.map(\.title) == ["Unpin", "Rename…", "Mark as Read", "Archive", "Delete"])
        #expect(read.entries.last?.isDestructive == true)
    }

    @Test("what the Chats row and the chat header both offer is named and drawn the same")
    func sharedVocabulary() {
        let header = Set(ChatHeaderMenu(inputs()).chat)
        let row = Set(SessionRowMenu(isPinned: false, isUnread: false, canMove: true).entries)
        #expect(header.intersection(row) == [.pin(isPinned: false), .rename, .moveToProject, .delete])
    }
}
