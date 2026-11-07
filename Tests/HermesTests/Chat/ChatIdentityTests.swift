import Foundation
import HermesChat
import HermesCore
import SwiftUI
import Testing
@testable import Hermes

/// Row identity, fade-in bookkeeping, drafts, the opening phase and the small pure helpers of the transcript views.
@MainActor
@Suite("Chat rows, drafts and phases")
struct ChatIdentityTests {
    // MARK: Row identity

    @Test("a finished turn keeps the ids its rows were shown with, and an expanded reasoning block stays expanded")
    func rowsKeepTheirIdentityWhenTheTurnIsPersisted() async throws {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }
        let rt = "rt-s1"

        harness.emit(.messageStart(turnID: "t"), runtimeID: rt)
        harness.emit(.reasoningDelta(text: "Thinking it over."), runtimeID: rt)
        harness.emit(.messageDelta(text: "Hello", segment: 0, turnID: "t"), runtimeID: rt)
        #expect(await eventually { harness.model.transcript.assistantTexts.last == "Hello" })

        let liveIDs = harness.model.contentRows.map(\.id)
        let reasoningID = try #require(harness.model.rows.compactMap { row -> String? in
            if case let .reasoning(block) = row { block.id } else { nil }
        }.first)
        harness.model.toggleExpanded(reasoningID)

        harness.emit(
            .messageComplete(MessageCompletion(text: "Hello", status: .complete, finalAssistantRowID: 9)), runtimeID: rt
        )
        #expect(await eventually { !harness.model.isRunning })

        #expect(harness.model.transcript.items.contains { $0.id == "row-9" }, "the reducer re-keyed the final bubble")
        #expect(harness.model.contentRows.map(\.id) == liveIDs, "the rows did not change identity")
        #expect(harness.model.presentation.expandedIDs.contains(reasoningID))
        #expect(harness.model.presentation.expansion(of: harness.model.rows[2]) == [reasoningID])
    }

    @Test("aliases follow a live id that was re-keyed in place and nothing else")
    func aliasUpdates() {
        let live = ["row-1", "live-reasoning-3"]
        let rekeyed = RowIdentity.aliasUpdates(old: live, new: ["row-1", "row-9-reasoning"], existing: [:])
        #expect(rekeyed == ["row-9-reasoning": "live-reasoning-3"])
        // An id that merely moved is not a re-key.
        #expect(RowIdentity.aliasUpdates(old: ["live-a", "live-b"], new: ["live-b", "live-a"], existing: [:]).isEmpty)
        // A different number of items is a structural change, not a re-key.
        #expect(RowIdentity.aliasUpdates(old: live, new: ["row-1"], existing: [:]).isEmpty)
        // Re-keying an already aliased id keeps pointing at the first-seen id.
        #expect(RowIdentity.aliasUpdates(old: ["row-9"], new: ["row-10"], existing: ["row-9": "live-x"]) == ["row-10": "live-x"])
        // Ids that never were live ids stay as they are.
        #expect(RowIdentity.aliasUpdates(old: ["row-1"], new: ["row-2"], existing: [:]).isEmpty)
    }

    @Test("rows built with an alias show the first-seen id")
    func rowsUseAliases() {
        let items: [TranscriptItem] = [
            .reasoning(ReasoningBlock(id: "row-9-reasoning", text: "r", isStreaming: false)),
            .assistant(AssistantMessage(id: "row-9", text: "a", isStreaming: false, timestamp: nil)),
        ]
        let rows = ChatRow.build(
            items: items, answered: [], requests: [], aliases: ["row-9-reasoning": "live-reasoning-1", "row-9": "live-assistant-2"]
        )
        #expect(rows.map(\.id) == ["live-reasoning-1", "live-assistant-2"])
    }

    @Test("only rows that appear after the chat loaded fade in")
    func freshRows() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }
        #expect(harness.model.presentation.freshIDs.isEmpty, "the loaded history just appears")

        harness.model.composer.draft = "next"
        harness.model.send()
        let localID = harness.model.transcript.lastUser?.id ?? ""
        #expect(!localID.isEmpty)
        #expect(harness.model.presentation.freshIDs == [localID])
    }

    @Test("a cached chat's first server copy just appears, whatever it changed: nothing slides in")
    func cachedOpenDoesNotAnimateTheRefresh() async {
        let stale = Fixture.history()
        let fresh = stale + [
            RawMessage(rowID: 3, role: .user, content: "And a third?", timestamp: Date(timeIntervalSince1970: 3)),
            RawMessage(rowID: 4, role: .assistant, content: "Plum.", timestamp: Date(timeIntervalSince1970: 4)),
        ]
        let harness = ChatHarness(target: .session(Fixture.summary()), history: fresh, cached: stale)
        #expect(harness.model.contentRows.count == 2, "the cached copy is on screen in the first frame")
        await harness.start()
        defer { harness.stop() }
        #expect(await eventually { harness.model.contentRows.count == 4 })
        #expect(harness.model.presentation.freshIDs.isEmpty, "rows the refresh added are not animated")

        harness.emit(.messageStart(turnID: "t"), runtimeID: "rt-s1")
        harness.emit(.messageDelta(text: "Later", segment: 0, turnID: "t"), runtimeID: "rt-s1")
        #expect(await eventually { harness.model.transcript.assistantTexts.last == "Later" })
        #expect(!harness.model.presentation.freshIDs.isEmpty, "rows that arrive live fade in")
    }

    @Test("a sent message keeps its row when the history later shows it under its persisted id")
    func sentMessageKeepsItsRowAcrossReattach() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history()) { _, gateway in
            gateway.update { $0.submitResult = .success(SubmitReceipt(status: .streaming, userRowID: 3)) }
        }
        await harness.start()
        defer { harness.stop() }

        harness.model.composer.draft = "next"
        harness.model.send()
        #expect(await eventually { harness.model.transcript.lastUser?.delivery == .sent })
        let shownID = harness.model.rows.last { if case .user = $0 { true } else { false } }?.id
        #expect(shownID?.hasPrefix("local-") == true)

        // The socket drops and comes back: the history now holds the message as row 3.
        harness.dashboard.update {
            $0.messagesResult = .success(
                Fixture.history() + [RawMessage(rowID: 3, role: .user, content: "next", timestamp: Date(timeIntervalSince1970: 3))]
            )
        }
        harness.gateway.setConnectionState(.reconnecting(attempt: 1, retryIn: 1))
        harness.gateway.setConnectionState(.connected)
        #expect(await eventually { harness.model.transcript.items.contains { $0.id == "row-3" } })
        #expect(harness.model.rows.contains { $0.id == shownID }, "the row did not change identity")
        #expect(harness.model.presentation.freshIDs == [shownID ?? ""], "and it did not fade in a second time")
    }

    @Test("tool groups only expose their own expanded ids")
    func expansionIsScopedToTheRow() async {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        defer { harness.stop() }
        let tools = ["a", "b", "c"].map { ToolActivity(id: "tool-\($0)", name: "terminal", status: .succeeded) }
        let group = ChatRow.tools(id: "tools-tool-a", tools)
        let other = ChatRow.tools(id: "tools-tool-z", [ToolActivity(id: "tool-z", name: "terminal", status: .succeeded)])

        harness.model.toggleExpanded("tools-tool-a")
        harness.model.toggleExpanded("tool-b")
        harness.model.toggleExpanded("tool-z")
        let presentation = harness.model.presentation
        #expect(presentation.expansion(of: group) == ["tools-tool-a", "tool-b"])
        #expect(presentation.expansion(of: other) == ["tool-z"])
        #expect(presentation.expansion(of: .answered(AnsweredRequest(id: "x", afterItemID: nil, symbol: "s", text: "t"))).isEmpty)
    }

    // MARK: Opening phase

    @Test("a chat without stored history is ready at once; one with history is loading until it arrives")
    func initialPhase() {
        func model(_ target: ChatTarget) -> ChatViewModel {
            ChatHarness(target: target).model
        }
        #expect(model(.newChat(profile: nil)).phase == .ready, "no fake skeleton for an empty chat")
        #expect(model(.bot(Fixture.bot())).phase == .ready)
        #expect(model(.bot(Fixture.bot(canonical: "c1"))).phase == .loading)
        #expect(model(.session(Fixture.summary())).phase == .loading)
    }

    @Test("a gateway that gave up shows a failure with Try again instead of loading forever")
    func gatewayFailureFailsTheOpening() async {
        let harness = ChatHarness(target: .session(Fixture.summary())) { _, gateway in
            gateway.update { $0.connectionState = .failed(reason: "Hermes is unreachable") }
        }
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { harness.model.phase == .failed("Hermes is unreachable") })

        // Once the socket is back, "Try again" opens the chat.
        harness.gateway.update { $0.connectionState = .connected }
        await harness.model.attach()
        #expect(harness.model.phase == .ready)
    }

    @Test("a new chat stays usable when the gateway failed: the failure is a toast, not a blocking screen")
    func gatewayFailureOnNewChat() async {
        let harness = ChatHarness(target: .newChat(profile: nil)) { _, gateway in
            gateway.update { $0.connectionState = .failed(reason: "Hermes is unreachable") }
        }
        harness.begin()
        defer { harness.stop() }
        #expect(await eventually { harness.model.errorMessage == "Hermes is unreachable" })
        #expect(harness.model.phase == .ready)
    }

    // MARK: Drafts

    @Test("a half-typed message comes back when the chat is opened again, and a sent one does not")
    func draftsSurviveLeavingTheChat() async {
        let drafts = ChatDraftStore()
        let first = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history(), drafts: drafts)
        await first.start()
        first.model.composer.draft = "almost done typ"
        first.stop()
        let key = ChatTarget.draftKey(forStoredID: "s1", profile: nil)
        #expect(await eventually { drafts.draft(for: key) == "almost done typ" })

        let second = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history(), drafts: drafts)
        #expect(second.model.composer.draft == "almost done typ")
        await second.start()
        second.model.send()
        second.stop()
        #expect(await eventually { drafts.draft(for: key) == nil })

        let third = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history(), drafts: drafts)
        #expect(third.model.composer.draft.isEmpty)
        #expect(ChatHarness(target: .session(Fixture.summary(id: "other")), drafts: drafts).model.composer.draft.isEmpty)
        #expect(
            ChatHarness(target: .session(Fixture.summary(profile: "scout")), drafts: drafts).model.composer.draft.isEmpty,
            "the same id in another agent is another chat"
        )
    }

    // MARK: Pure view helpers

    @Test("skeleton lines are never negative, even in a container narrower than the padding")
    func skeletonWidths() {
        #expect(TranscriptSkeleton.lineWidth(container: 0, fraction: 0.6) == 0)
        #expect(TranscriptSkeleton.lineWidth(container: 20, fraction: 1) == 0)
        #expect(TranscriptSkeleton.lineWidth(container: 402, fraction: 0.5) == (402 - 32) * 0.5)
    }

    @Test("thumbnail boxes fit the maximum side on the long edge and keep the aspect ratio")
    func thumbnailSizes() {
        let wide = AttachmentThumbnail.boxSize(aspect: CGSize(width: 3000, height: 2000), maxSide: 220)
        #expect(abs(wide.width - 220) < 0.001 && abs(wide.height - 220 * 2 / 3) < 0.001)
        // A portrait image fits by its height.
        let tall = AttachmentThumbnail.boxSize(aspect: CGSize(width: 600, height: 1200), maxSide: 220)
        #expect(abs(tall.height - 220) < 0.001 && abs(tall.width - 110) < 0.001)
        // Degenerate input yields a usable square instead of zero or NaN.
        #expect(AttachmentThumbnail.boxSize(aspect: .zero, maxSide: 220) == CGSize(width: 220, height: 220))
    }

    @Test("distance from the bottom accounts for the composer inset and is zero at the end")
    func distanceFromBottom() {
        func geometry(offsetY: CGFloat, content: CGFloat = 2000) -> ScrollGeometry {
            ScrollGeometry(
                contentOffset: CGPoint(x: 0, y: offsetY), contentSize: CGSize(width: 400, height: content),
                contentInsets: EdgeInsets(top: 0, leading: 0, bottom: 90, trailing: 0), containerSize: CGSize(width: 400, height: 800)
            )
        }
        // Resting at the end: the scroll view's offset is content + inset - container.
        let atEnd = ScrollExtent.distanceFromBottom(geometry(offsetY: 2000 + 90 - 800))
        let above = ScrollExtent.distanceFromBottom(geometry(offsetY: 2000 + 90 - 800 - 150))
        #expect(abs(atEnd) < 0.001)
        #expect(abs(above - 150) < 0.001)
    }

    @Test("the image cache charges decoded bytes and is bounded")
    func imageCacheCost() {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 50))
        let image = renderer.image { _ in UIColor.red.setFill() }
        #expect(MediaImageLoader.cost(of: image) == Int(100 * image.scale * 50 * image.scale) * 4)
    }

    @Test("a cached image is served again without asking the dashboard")
    func imageCacheHit() async throws {
        let dashboard = FakeDashboard()
        let png = try #require(UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { _ in
            UIColor.blue.setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }.pngData())
        dashboard.update { $0.mediaResult = .success(png) }
        let loader = MediaImageLoader(dashboard: dashboard)
        let attachment = MessageAttachment(kind: .image, path: "/host/a.png", name: "a.png")

        #expect(loader.cachedImage(for: attachment, maxPixel: 100) == nil)
        let first = await loader.image(for: attachment, maxPixel: 100)
        #expect(first != nil)
        #expect(loader.cachedImage(for: attachment, maxPixel: 100) != nil)
        _ = await loader.image(for: attachment, maxPixel: 100)
        #expect(dashboard.calls.filter { $0.hasPrefix("media(") }.count == 1)
    }

    @Test("the staged attachment is the bubble's preview: the original data, not a thumbnail; a document keeps it for Quick Look")
    func previewKeepsTheOriginal() {
        let preview = ChatViewModel.preview(of: Fixture.image("a.jpg"))
        #expect(preview.kind == .image && preview.localPreview == Data([1, 2, 3]))
        let document = ChatViewModel.preview(of: Fixture.file())
        #expect(document.kind == .file && document.localPreview == Data("hello".utf8))
    }
}
