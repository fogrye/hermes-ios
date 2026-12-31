import HermesChat
import HermesCore
import SwiftUI
import Testing
import UIKit

@testable import Hermes

/// A chat screen that is popped must free its view model (opening a chat 100 times in one process kept 99 of them).
@MainActor
struct ChatLeakTests {
    @Test("a chat's model is freed once its screen's run task is cancelled")
    func modelIsFreedAfterTheScreenGoes() async {
        weak var weakModel: ChatViewModel?
        do {
            let h = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
            await h.start()
            weakModel = h.model
            h.stop()
        }
        #expect(await eventually { weakModel == nil }, "the view model outlived its screen")
    }

    /// The real screen: a `ChatView` pushed on a navigation stack and popped again must free its model. What the screen
    /// publishes to the environment and the focused scene values can outlive it (SwiftUI's rich-text editor kept the
    /// environment it was made with; the composer is a UIKit text view now), so none of it may capture the screen or the model.
    @Test("a popped chat screen frees its model")
    func poppedScreenFreesItsModel() async throws {
        let created = WeakModel()
        let router = ScreenRouter()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        var window: UIWindow? = UIWindow(windowScene: scene)
        window?.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window?.rootViewController = UIHostingController(rootView: LeakStack(router: router) {
            let h = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
            created.model = h.model
            return h.model
        })
        window?.makeKeyAndVisible()

        router.path = [1]
        let opened = await eventually(timeout: .seconds(20)) { created.model?.phase == .ready }
        #expect(opened, "the chat never opened")
        // The screen has appeared fully (its key actions are installed on appear): the push has finished and the
        // transcript shows cells. Popping an earlier one would pass without testing anything.
        let root = try #require(window?.rootViewController)
        let shown = await eventually(timeout: .seconds(20)) {
            Self.hasFinishedPushing(root) && Self.transcript(in: window)?.visibleCells.isEmpty == false
        }
        #expect(shown, "the screen never finished appearing")
        router.path = []
        #expect(await eventually(timeout: .seconds(20)) { Self.transcript(in: window) == nil }, "the popped screen is still on screen")
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        let freed = await eventually(timeout: .seconds(10)) { created.model == nil }
        #expect(freed, "the view model outlived its popped screen")
    }

    /// Opening and closing a chat 100 times in one process (the original report: 99 of 100 models stayed alive) leaves none of
    /// them behind once the screens are gone.
    @Test("a hundred open and close cycles keep no model alive")
    func hundredCyclesKeepNoModelAlive() async throws {
        try await hundredCycles { ChatHarness(target: .session(Fixture.summary()), history: Fixture.history()) }
    }

    /// The same for a Bot Chat, whose header has no popover but an avatar and a title that both open the agent's page.
    @Test("a hundred open and close cycles of a Bot Chat keep no model alive")
    func hundredBotChatCyclesKeepNoModelAlive() async throws {
        try await hundredCycles { ChatHarness(target: .bot(Fixture.bot(name: "scout", canonical: "s1")), history: Fixture.history()) }
    }

    private func hundredCycles(_ makeHarness: @escaping () -> ChatHarness) async throws {
        let created = WeakModels()
        let router = ScreenRouter()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        var window: UIWindow? = UIWindow(windowScene: scene)
        window?.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window?.rootViewController = UIHostingController(rootView: LeakStack(router: router) {
            let h = makeHarness()
            created.models.append(WeakBox(model: h.model))
            return h.model
        })
        window?.makeKeyAndVisible()
        let root = try #require(window?.rootViewController)

        for cycle in 1...100 {
            // The first ten slide in and out as in the app; the slides of all hundred were 200 s of the suite. Off for these
            // changes only: other suites measure motion at the same time.
            var transaction = Transaction()
            transaction.disablesAnimations = cycle > 10
            withTransaction(transaction) { router.path = [cycle] }
            let shown = await eventually(timeout: .seconds(20)) {
                Self.hasFinishedPushing(root) && Self.transcript(in: window)?.visibleCells.isEmpty == false
            }
            try #require(shown, "cycle \(cycle): the screen never finished appearing")
            withTransaction(transaction) { router.path = [] }
            let gone = await eventually(timeout: .seconds(20)) { Self.transcript(in: window) == nil }
            try #require(gone, "cycle \(cycle): the popped screen is still on screen")
        }
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        #expect(created.models.count == 100, "every cycle made one model")
        let freed = await eventually(timeout: .seconds(20)) { created.models.allSatisfy { $0.model == nil } }
        #expect(freed, "\(created.models.filter { $0.model != nil }.count) of 100 view models outlived their popped screens")
    }

    /// The transcript's collection view in the window, when the chat screen is on it.
    private static func transcript(in window: UIWindow?) -> UICollectionView? {
        func find(_ view: UIView) -> UICollectionView? {
            if let collection = view as? TranscriptCollectionView { return collection }
            for child in view.subviews { if let found = find(child) { return found } }
            return nil
        }
        return window.flatMap(find)
    }

    /// The navigation stack has two screens and is not in the middle of a transition.
    private static func hasFinishedPushing(_ controller: UIViewController) -> Bool {
        if let navigation = controller as? UINavigationController {
            return navigation.viewControllers.count > 1 && navigation.transitionCoordinator == nil
        }
        return controller.children.contains { hasFinishedPushing($0) }
    }

    /// The transcript's collection view keeps the actions and the environment it was given in its cells; a popped screen must
    /// still free the model they reach (the closures hold it weakly).
    @Test("the transcript's cells do not keep the model alive")
    func transcriptCellsDoNotRetainTheModel() async throws {
        weak var weakModel: ChatViewModel?
        var window: UIWindow?
        do {
            let h = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
            await h.start()
            weakModel = h.model
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            window = UIWindow(windowScene: scene)
            window?.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            window?.rootViewController = UIHostingController(rootView: ChatTranscriptView(model: h.model))
            window?.makeKeyAndVisible()
            #expect(
                await eventually(timeout: .seconds(20)) { Self.transcript(in: window)?.visibleCells.isEmpty == false },
                "the transcript never showed a cell"
            )
            h.stop()
        }
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        #expect(await eventually { weakModel == nil }, "the view model outlived a transcript that showed it")
    }
}

@MainActor
private final class WeakBox {
    weak var model: ChatViewModel?
    init(model: ChatViewModel) { self.model = model }
}

@MainActor
private final class WeakModels {
    var models: [WeakBox] = []
}

@MainActor
private final class WeakModel {
    weak var model: ChatViewModel?
}

@MainActor
@Observable
private final class ScreenRouter {
    var path: [Int] = []
}

private struct LeakStack: View {
    @Bindable var router: ScreenRouter
    let make: () -> ChatViewModel

    var body: some View {
        NavigationStack(path: $router.path) {
            Text("root").navigationDestination(for: Int.self) { _ in LeakScreen(make: make) }
        }
    }
}

/// What `ChatScreen` does: the model is made by the first `body` and kept by the holder.
private struct LeakScreen: View {
    let make: () -> ChatViewModel
    @State private var holder = ChatModelHolder()

    var body: some View {
        ChatView(model: holder.model(make: make))
    }
}
