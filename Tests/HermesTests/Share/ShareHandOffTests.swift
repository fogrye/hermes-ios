import Foundation
import HermesCore
import HermesShare
import Testing
@testable import Hermes

/// What `MainTabView` does with a share the extension left in the App Group: `ShareInbox.claim` → `shareTarget` →
/// `register` → the chat's view model starts with the text in its composer and the files loading as attachments.
@MainActor
@Suite("Share hand-off")
struct ShareHandOffTests {
    @MainActor
    private final class Rig {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hermes-handoff-\(UUID().uuidString)", isDirectory: true)
        let store: ShareImportStore
        let session: AppSession

        init() {
            let container = ShareContainer(root: root)
            store = ShareImportStore(container: container)
            session = AppSession(
                account: FakeAuth.account, dashboard: FakeDashboard(), gateway: FakeGateway(), cron: FakeCron(), memory: FakeMemory(),
                projects: FakeProjects(), preferences: Preferences(defaults: TestDefaults.make()),
                media: MediaFactory(
                    makeRecorder: { FakeVoiceRecorder() }, makeTranscriber: { _, _, _ in FakeTranscriber(result: .success("")) }
                ),
                defaults: TestDefaults.make(), shareContainer: container, sleep: noSleep, signOut: {}
            )
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        /// What the extension does: files first, the manifest last.
        func stage(destination: ShareDestination, text: String, files: [String] = ["Report.pdf"]) throws -> ShareImport {
            let id = UUID().uuidString
            let directory = try store.beginStaging(id: id)
            var attachments: [ShareAttachment] = []
            for (index, name) in files.enumerated() {
                let folder = directory.appendingPathComponent("\(index + 1)", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data("%PDF-1.4".utf8).write(to: folder.appendingPathComponent(name))
                attachments.append(ShareAttachment(
                    filename: name, storedName: "\(index + 1)/\(name)", typeIdentifier: "com.adobe.pdf", size: 8, isImage: false
                ))
            }
            let manifest = ShareImport(id: id, destination: destination, text: text, attachments: attachments, autoSend: false)
            try store.commit(manifest)
            return manifest
        }
    }

    @Test("a share opens a new chat with its agent: the text is in the composer at once, the file loads, the staged copy goes")
    func newChat() async throws {
        let rig = Rig()
        let item = try rig.stage(destination: ShareDestination(profile: "ops"), text: "Look at this")

        let share = try #require(await rig.session.shareInbox.claim(id: item.id))
        #expect(share.manifest.id == item.id && share.manifest.text == item.text && share.manifest.attachments == item.attachments)
        #expect(rig.store.pending().isEmpty, "claiming takes the share out of the waiting ones")
        #expect(await rig.session.shareInbox.claim(id: item.id) == nil, "a share is claimed once")

        let target = await rig.session.shareTarget(for: share.manifest.destination)
        guard case let .newChat(profile, instance, _) = target else {
            Issue.record("a share for a new chat opened \(target)")
            return
        }
        #expect(profile == "ops")
        #expect(instance >= 1_000_000, "a share's chat never equals one that /new counts up to")
        rig.session.shareInbox.register(share, for: target)

        let model = rig.session.makeChatViewModel(for: target)
        #expect(model.composer.draft == "Look at this", "the text is there in the chat's first frame")
        #expect(await eventually { model.composer.attachments.map(\.filename) == ["Report.pdf"] })
        #expect(
            await eventually { !FileManager.default.fileExists(atPath: share.directory.path) },
            "the staged files go once they are loaded"
        )

        let again = rig.session.makeChatViewModel(for: target)
        #expect(again.composer.draft.isEmpty && again.composer.attachments.isEmpty, "the chat takes the share once")
    }

    @Test("a share for an existing chat opens that chat, and another chat of the same agent gets nothing")
    func existingChat() async throws {
        let rig = Rig()
        let item = try rig.stage(
            destination: ShareDestination(profile: "ops", sessionID: "s1"), text: "Also this", files: ["a.pdf", "b.pdf"]
        )
        let share = try #require(await rig.session.shareInbox.claim(id: nil), "no id: the oldest waiting share")
        #expect(share.manifest.id == item.id)

        let target = await rig.session.shareTarget(for: share.manifest.destination)
        #expect(target.storedID == "s1")
        rig.session.shareInbox.register(share, for: target)

        let other = rig.session.makeChatViewModel(for: .newChat(profile: "ops", instance: 1))
        #expect(other.composer.draft.isEmpty, "only the chat the share was registered for takes it")

        let model = rig.session.makeChatViewModel(for: target)
        #expect(model.composer.draft == "Also this")
        #expect(
            await eventually { model.composer.attachments.map(\.filename) == ["a.pdf", "b.pdf"] },
            "the files become chips in the order they were shared"
        )
    }
}
