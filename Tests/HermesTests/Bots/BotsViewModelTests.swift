import Foundation
import HermesCore
import Testing
import UIKit
@testable import Hermes

@MainActor
struct BotsViewModelTests {
    private func bot(
        _ name: String,
        display: String? = nil,
        description: String? = nil,
        model: String? = nil,
        isDefault: Bool = false,
        hasAvatar: Bool = false,
        lastActiveHoursAgo: Double? = nil,
        pinned: Bool = false,
        hidden: Bool = false,
        image: String? = nil,
        working: Bool = false
    ) -> BotProfile {
        BotProfile(
            name: name, displayName: display, description: description, model: model, isDefault: isDefault, hasAvatar: hasAvatar,
            lastSession: lastActiveHoursAgo.map { BotSessionRef(id: "s-\(name)", lastActive: testNow.addingTimeInterval(-$0 * 3_600)) },
            isWorking: working,
            meta: (pinned || hidden || image != nil)
                ? BotMeta(image: image, imageKind: image == nil ? nil : "photo", pinned: pinned, hidden: hidden)
                : nil
        )
    }

    private func makeModel(_ bots: [BotProfile], sleeper: ManualSleeper = ManualSleeper()) -> (BotsViewModel, FakeGateway, ManualSleeper) {
        let gateway = FakeGateway()
        gateway.update { $0.bots = bots }
        return (BotsViewModel(gateway: gateway, sleep: sleeper.sleep), gateway, sleeper)
    }

    // MARK: Ordering and filtering

    @Test func pinnedFirstThenMostRecentActivityThenNameWithNeverActiveLast() async {
        let (model, _, _) = makeModel([
            bot("zeta", lastActiveHoursAgo: 5),
            bot("alpha"),
            bot("beta"),
            bot("pinned-old", lastActiveHoursAgo: 900, pinned: true),
            bot("recent", lastActiveHoursAgo: 1),
        ])
        await model.loadIfNeeded()
        #expect(model.visibleBots.map(\.name) == ["pinned-old", "recent", "zeta", "alpha", "beta"])
    }

    @Test func hiddenBotsAreExcludedEvenWhenTheyMatchTheSearch() async {
        let (model, _, _) = makeModel([bot("shown", display: "Researcher"), bot("secret", display: "Researcher II", hidden: true)])
        await model.loadIfNeeded()
        #expect(model.visibleBots.map(\.name) == ["shown"])
        model.searchText = "research"
        #expect(model.visibleBots.map(\.name) == ["shown"])
    }

    @Test func searchMatchesTitleHandleDescriptionAndModel() async {
        let (model, _, _) = makeModel([
            bot("coder", display: "Code Helper", description: "writes Swift", model: "gpt-x"),
            bot("writer", description: "drafts prose", model: "claude-y"),
        ])
        await model.loadIfNeeded()

        model.searchText = "helper"
        #expect(model.visibleBots.map(\.name) == ["coder"])
        model.searchText = "WRITER"
        #expect(model.visibleBots.map(\.name) == ["writer"])
        model.searchText = "swift"
        #expect(model.visibleBots.map(\.name) == ["coder"])
        model.searchText = "claude"
        #expect(model.visibleBots.map(\.name) == ["writer"])
        model.searchText = "   "
        #expect(model.visibleBots.count == 2)
    }

    // MARK: Loading and avatars

    @Test func loadingPopulatesAndLoadIfNeededRunsOnce() async {
        let (model, gateway, _) = makeModel([bot("a")])
        #expect(model.loadState == .idle)
        await model.loadIfNeeded()
        await model.loadIfNeeded()
        #expect(model.loadState == .loaded)
        #expect(gateway.calls.filter { $0 == "listBots" }.count == 1)
    }

    @Test func listFailureShowsFailedStateAndRefreshRecovers() async {
        let (model, gateway, _) = makeModel([bot("a")])
        gateway.update { $0.listBotsError = GatewayError.notConnected }
        await model.loadIfNeeded()
        #expect(model.loadState == .failed("Couldn't load bots"))
        #expect(model.bots.isEmpty)

        gateway.update { $0.listBotsError = nil }
        await model.refresh()
        #expect(model.loadState == .loaded)
        #expect(model.bots.map(\.name) == ["a"])
    }

    @Test func aFailedRefreshKeepsTheBotsOnScreen() async {
        let (model, gateway, _) = makeModel([bot("a")])
        await model.loadIfNeeded()
        gateway.update { $0.listBotsError = GatewayError.notConnected }
        await model.refresh()
        #expect(model.loadState == .loaded)
        #expect(model.bots.map(\.name) == ["a"])
    }

    private static func png(width: CGFloat, height: CGFloat) -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: width, height: height)).pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(origin: .zero, size: CGSize(width: width, height: height)))
        }
    }

    @Test func avatarsAreFetchedOnlyForBotsThatHaveOne() async {
        let (model, gateway, _) = makeModel([bot("with", hasAvatar: true), bot("without")])
        gateway.update { $0.avatars["with"] = Data([0x89, 0x50, 0x4E, 0x47]) }

        await model.loadIfNeeded()
        await model.avatarLoadsFinished()
        #expect(gateway.calls.filter { $0.hasPrefix("botAvatar") } == ["botAvatar(with)"])
        #expect(model.avatar(for: model.bots.first { $0.name == "with" }!) == nil, "bytes that are not an image never decode")
    }

    @Test func avatarImagesAreDecodedOnceAndDownsampled() async throws {
        let (model, gateway, _) = makeModel([bot("with", hasAvatar: true)])
        gateway.update { $0.avatars["with"] = Self.png(width: 1024, height: 512) }

        await model.loadIfNeeded()
        await model.avatarLoadsFinished()
        let image = try #require(model.avatar(for: model.bots[0]))
        let longEdge = max(image.size.width, image.size.height) * image.scale
        #expect(longEdge <= 256, "thumbnails are capped at 256 px")

        await model.refresh()
        await model.avatarLoadsFinished()
        #expect(model.avatar(for: model.bots[0]) === image, "an unchanged avatar is not decoded again")
        #expect(gateway.calls.filter { $0 == "botAvatar(with)" }.count == 1, "and not fetched again")
    }

    @Test func embeddedPhotoMetaIsDecodedWithoutAFetch() async {
        let dataURL = "data:image/png;base64,\(Self.png(width: 64, height: 64).base64EncodedString())"
        let (model, gateway, _) = makeModel([bot("photo", hasAvatar: false, image: dataURL)])
        await model.loadIfNeeded()
        await model.avatarLoadsFinished()
        #expect(model.avatar(for: model.bots[0]) != nil)
        #expect(!gateway.calls.contains { $0.hasPrefix("botAvatar") }, "nothing was fetched")
    }

    @Test func malformedEmbeddedImageIsIgnored() {
        #expect(BotsViewModel.embeddedImage(bot("x", image: "not a data url")) == nil)
        #expect(BotsViewModel.embeddedImage(bot("x", image: "data:image/png;base64")) == nil)
    }

    @Test func anOlderListAnsweredLateDoesNotOverwriteANewerOne() async {
        let (model, gateway, _) = makeModel([bot("old")])
        await model.loadIfNeeded()
        let gate = AsyncGate()
        gateway.update { $0.listBotsGate = gate }
        let slow = Task { await model.refresh() }   // captures ["old"], then parks
        #expect(await eventually { gate.waiterCount == 1 })

        gateway.update { $0.bots = [bot("new")] }
        await model.refresh()                       // answered at once with ["new"]
        #expect(model.bots.map(\.name) == ["new"])

        gate.open()
        await slow.value
        #expect(model.bots.map(\.name) == ["new"], "the stale answer is discarded")
    }

    // MARK: Live refresh

    @Test func sessionsChangedRefreshesTheListOnceForABurst() async {
        let (model, gateway, sleeper) = makeModel([bot("a")])
        await model.loadIfNeeded()
        model.start()

        gateway.update { $0.bots = [bot("a"), bot("b")] }
        for _ in 0..<4 { gateway.emit(GatewayEvent(sessionID: nil, kind: .sessionsChanged)) }
        #expect(await eventually { sleeper.pendingCount == 1 })
        for _ in 0..<3 { await drainMainActor() }  // the rest of the burst is consumed inside the open window
        sleeper.releaseAll()
        #expect(await eventually { model.bots.count == 2 })
        await drainMainActor()
        #expect(sleeper.pendingCount == 0, "the burst opened one window, not one per event")
        #expect(gateway.calls.filter { $0 == "listBots" }.count == 2)
        model.stop()
    }
}
