import Foundation
import HermesChat
import HermesCore
import HermesMarkdownUI
import Testing
@testable import Hermes

@MainActor
@Suite("Workspace blend")
struct WorkspaceBlendTests {
    private let beacon = ChatWorkspaceInfo(
        projectID: "p_1", name: "Beacon", color: nil, icon: nil, branch: "main", isGit: true, folder: "/work/beacon"
    )

    private func chat(_ id: String, hidden: Bool = false) -> SessionSummary {
        SessionSummary(id: id, title: "Chat \(id)", hidden: hidden)
    }

    @Test("a stored project offers files, project page, new chat, copy path and switching; its chats are listed too")
    func storedProject() {
        let node = ProjectTreeNode(id: "p_1", label: "Beacon", path: "/work/beacon", sessionCount: 2)
        let model = WorkspaceSheetModel(
            info: beacon, folder: "/work/beacon", node: node, storedProjectID: "p_1", currentChat: "a",
            recentChats: [chat("a"), chat("b"), chat("c", hidden: true), chat("d")], canBrowseFiles: true, canMove: true, isMoving: false
        )
        #expect(model.title == "Beacon" && model.subtitle == "Project · Git" && model.branch == "main")
        #expect(model.rows.map(\.action) == [.files, .chats(nodeID: "p_1"), .project(id: "p_1"), .newChat, .copyPath])
        #expect(model.recent.isEmpty, "the project page lists the newest chats")
        #expect(model.moveRow?.title == "Switch Project…" && model.moveRow?.isEnabled == true)
    }

    @Test("a detected repository has no page, so its chats are listed here")
    func detectedRepository() {
        var auto = beacon
        auto.isAuto = true
        let node = ProjectTreeNode(id: "r_1", label: "Beacon", path: "/work/beacon", sessionCount: 2)
        let model = WorkspaceSheetModel(
            info: auto, folder: "/work/beacon", node: node, storedProjectID: nil, currentChat: "a",
            recentChats: [chat("a"), chat("b"), chat("c", hidden: true), chat("d")], canBrowseFiles: true, canMove: true, isMoving: false
        )
        #expect(model.rows.map(\.action) == [.files, .chats(nodeID: "r_1"), .newChat, .copyPath])
        #expect(model.rows[1].subtitle == "2 chats")
        #expect(model.recent.map(\.title) == ["Chat b", "Chat d"], "this chat and hidden ones are left out")
    }

    @Test("a chat without a project says so, offers to move, and has no project rows")
    func noProject() {
        let model = WorkspaceSheetModel(
            info: nil, folder: "/home/me", node: nil, storedProjectID: nil, canBrowseFiles: true, canMove: true, isMoving: true
        )
        #expect(model.title == "No project" && !model.hasProject)
        #expect(model.rows.map(\.action) == [.files, .copyPath])
        #expect(model.moveRow?.title == "Move to a Project…")
        #expect(model.moveRow?.isEnabled == false && model.moveRow?.subtitle == "Moving…")
    }

    @Test("without a file browser or projects those rows are absent; a detected repo has no project page")
    func capabilities() {
        var auto = beacon
        auto.isAuto = true
        let model = WorkspaceSheetModel(
            info: auto, folder: nil, node: nil, storedProjectID: nil, canBrowseFiles: false, canMove: false, isMoving: false
        )
        #expect(model.subtitle == "Detected repository")
        #expect(model.rows.map(\.action) == [.newChat, .copyPath])
        #expect(model.moveRow == nil)
    }

    @Test("a project's page leads with its newest visible chats")
    func home() {
        let chats = (1...5).map { chat("\($0)", hidden: $0 == 2) }
        #expect(ProjectHome.recentChats(chats).map(\.id) == ["1", "3", "4"])
        #expect(ProjectHome.recentChats(chats, limit: 1).map(\.id) == ["1"])
    }

    @Test("code spans and tool paths resolve against the chat's folder; unlinked code stays code")
    func linker() {
        let folder = "/work/beacon"
        #expect(ChatFileLinker.target(forCode: "src/main.py:7", folder: folder)?.path == "/work/beacon/src/main.py")
        #expect(ChatFileLinker.target(forCode: "src/main.py:7", folder: folder)?.line == 7)
        #expect(ChatFileLinker.target(forCode: "docs/", folder: folder)?.isFolder == true)
        #expect(ChatFileLinker.target(forCode: "console.log", folder: folder) == nil)
        #expect(ChatFileLinker.target(forCode: "src/main.py", folder: nil) == nil, "a relative path needs a folder")
        #expect(ChatFileLinker.target(forCode: "/etc/app.conf", folder: nil)?.path == "/etc/app.conf")
        #expect(ChatFileLinker.target(forCode: "/etc/hosts", folder: nil) == nil, "no extension, outside any folder")
        let none: @MainActor (MarkdownFileTarget, String?) -> Void = { _, _ in }
        let linker = ChatFileLinker(
            folder: folder, linksPaths: true, open: none, openAttachment: { _, _ in }, openMedia: { _, _ in }
        )
        #expect(linker.target(for: ToolFile(path: ".", isFolder: true))?.path == "/work/beacon")
        #expect(linker.target(for: ToolFile(path: "../x.md", isChange: true))?.path == "/work/x.md")
        let unlinked = ChatFileLinker(
            folder: folder, linksPaths: false, open: none, openAttachment: { _, _ in }, openMedia: { _, _ in }
        )
        #expect(unlinked.target(forCode: "src/main.py") == nil && unlinked.markdown == nil, "no file browsing: paths stay code")
        #expect(unlinked.target(for: ToolFile(path: "a.py")) == nil)
        #expect(linker.markdown != nil && linker != unlinked)
    }

    @Test("the pill cuts long names and keeps short ones")
    func pill() {
        #expect(WorkspacePill.clipped("Beacon", 18) == "Beacon")
        #expect(WorkspacePill.clipped("feature/very-long-branch-name", 16) == "feature/very-lo…")
    }

    @Test("a bare @ lists the top of the chat's folder (folders, then files) and a new chat sends its folder")
    func bareAt() async {
        let gateway = FakeGateway()
        gateway.chat.update {
            $0.pathCompletions["@"] = [PathSuggestion(text: "@diff", display: "@diff", meta: "git diff")]
            $0.pathCompletions["@folder:"] = [PathSuggestion(text: "@folder:src/", display: "src/", meta: "dir")]
            $0.pathCompletions["@file:"] = [PathSuggestion(text: "@file:README.md", display: "README.md", meta: "")]
        }
        let model = ComposerSuggestionsModel(
            service: gateway, scope: { .init(runtimeID: nil, profile: nil, cwd: "/work/beacon") }, sleep: { _ in }, debounce: .zero
        )
        model.draftChanged("@")
        #expect(await eventually { model.items.count == 3 })
        #expect(model.items.map(\.kind) == [.folder, .file, .reference])
        #expect(model.items.map(\.group) == ["Files", "Files", "References"])
        #expect(gateway.calls.contains("completePath.cwd(/work/beacon)"))
    }

    @Test("a file or folder start knows its first folder, and the sheet's rows keep stable ids")
    func ids() {
        let model = WorkspaceSheetModel(
            info: beacon, folder: "/work/beacon", node: nil, storedProjectID: nil, recentChats: [chat("b")], canBrowseFiles: true,
            canMove: true, isMoving: false
        )
        #expect(Set((model.rows + model.recent).map(\.id)).count == model.rows.count + model.recent.count)
    }
}
