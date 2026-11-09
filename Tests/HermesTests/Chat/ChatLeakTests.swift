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
        for _ in 0..<30 { await drainMainActor() }
        #expect(weakModel == nil, "the view model outlived its screen")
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
        // Let the screen appear fully (its key actions are installed on appear).
        try await Task.sleep(for: .seconds(1))
        router.path = []
        try await Task.sleep(for: .seconds(1))
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        let freed = await eventually(timeout: .seconds(10)) { created.model == nil }
        #expect(freed, "the view model outlived its popped screen")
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
            try await Task.sleep(for: .seconds(1))
            h.stop()
        }
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        for _ in 0..<30 { await drainMainActor() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(weakModel == nil, "the view model outlived a transcript that showed it")
    }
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
