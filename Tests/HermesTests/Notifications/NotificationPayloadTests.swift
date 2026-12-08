import Foundation
import HermesCore
import Testing
import UserNotifications
@testable import Hermes

private final class BundleAnchor {}

/// `Tests/HermesTests/Fixtures/notification-categories.json` is shared with the plugin repo `fogrye/hermes-live-activity` and kept identical to its `tests/fixtures/notification-categories.json`
/// (`test_notify.py` checks that every category the server names is in it).
private struct CategoryFixture: Decodable {
    struct Action: Decodable {
        var id: String
        var text: Bool?
        var auth: Bool?
    }

    var categories: [String: [Action]]

    static func load() throws -> Self {
        let url = try #require(Bundle(for: BundleAnchor.self).url(forResource: "notification-categories", withExtension: "json"))
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }
}

@Suite("Notification categories")
@MainActor
struct NotificationCategoryTests {
    @Test func theAppRegistersExactlyTheCategoriesTheServerNames() throws {
        let fixture = try CategoryFixture.load()
        let registered = Dictionary(uniqueKeysWithValues: NotificationCategories.all.map { ($0.identifier, $0) })
        #expect(Set(registered.keys) == Set(fixture.categories.keys))
        for (identifier, actions) in fixture.categories {
            let category = try #require(registered[identifier])
            #expect(category.actions.map(\.identifier) == actions.map(\.id), "\(identifier)")
            for (action, expected) in zip(category.actions, actions) {
                #expect((action is UNTextInputNotificationAction) == (expected.text ?? false), "\(identifier) \(expected.id)")
                #expect(action.options.contains(.authenticationRequired) == (expected.auth ?? false), "\(identifier) \(expected.id)")
            }
        }
    }

    @Test func allowNeedsTheDeviceUnlockedAndNeverOpensTheApp() throws {
        let approval = try #require(NotificationCategories.all.first { $0.identifier == NotificationCategory.approval })
        let allow = try #require(approval.actions.first { $0.identifier == NotificationActionID.allowOnce })
        let deny = try #require(approval.actions.first { $0.identifier == NotificationActionID.deny })
        #expect(allow.options.contains(.authenticationRequired) && !allow.options.contains(.foreground))
        #expect(deny.options.contains(.destructive) && !deny.options.contains(.foreground))
    }

    @Test func choiceIdentifiersRoundTrip() {
        for index in 0..<4 { #expect(NotificationActionID.choiceIndex(NotificationActionID.choice(index)) == index) }
        #expect(NotificationActionID.choiceIndex("choice.x") == nil && NotificationActionID.choiceIndex("deny") == nil)
    }
}

@Suite("Notification payload and command")
@MainActor
struct NotificationPayloadTests {
    private let userInfo: [AnyHashable: Any] = [
        "aps": ["alert": ["title": "Fix"], "category": "hermes.approval"],
        "hermes": [
            "event": "needs_input", "session": "20261120_101010_abcdef", "profile": "atlas", "server": "srv-1",
            "url": "hermes://chat?session=20261120_101010_abcdef&profile=atlas", "kind": "approval", "request": "call_0",
            "choices": ["red", "blue"], "room": "", "job": "j1",
        ],
    ]

    @Test func theServersDictionaryIsRead() throws {
        let payload = try #require(NotificationPayload(userInfo: userInfo))
        #expect(payload.event == .needsInput && payload.session == "20261120_101010_abcdef" && payload.profile == "atlas")
        #expect(payload.server == "srv-1" && payload.kind == "approval")
        #expect(payload.requestID == "call_0" && payload.choices == ["red", "blue"])
        #expect(payload.url?.absoluteString == "hermes://chat?session=20261120_101010_abcdef&profile=atlas")
        #expect(payload.room == nil, "an empty value is no value")
        #expect(payload.job == "j1" && payload.threadID == "20261120_101010_abcdef")
    }

    @Test func aNotificationThatIsNotFromThePluginHasNoPayload() {
        #expect(NotificationPayload(userInfo: ["aps": ["alert": "hi"]]) == nil)
    }

    @Test func aRoomNotificationThreadsByItsRoom() throws {
        let payload = try #require(NotificationPayload(userInfo: ["hermes": ["event": "other_client", "room": "room-1"]]))
        #expect(payload.threadID == "room-1" && payload.event == .otherClient)
    }

    @Test func actionsBecomeCommands() {
        #expect(NotificationCommand(actionIdentifier: UNNotificationDefaultActionIdentifier, userText: nil) == .open)
        #expect(NotificationCommand(actionIdentifier: UNNotificationDismissActionIdentifier, userText: nil) == .dismiss)
        #expect(NotificationCommand(actionIdentifier: "allow_once", userText: nil) == .allowOnce)
        #expect(NotificationCommand(actionIdentifier: "deny", userText: nil) == .deny)
        #expect(NotificationCommand(actionIdentifier: "choice.2", userText: nil) == .choice(2))
        #expect(NotificationCommand(actionIdentifier: "reply", userText: "  blue please \n") == .reply("blue please"))
        #expect(NotificationCommand(actionIdentifier: "reply", userText: "   ") == .open, "an empty reply answers nothing")
        #expect(NotificationCommand(actionIdentifier: "something.new", userText: nil) == .open)
    }

    @Test func onlyAnswersRunInTheBackground() {
        #expect([NotificationCommand.allowOnce, .deny, .choice(0), .reply("x")].allSatisfy { $0.answersInBackground })
        #expect(![NotificationCommand.open, .dismiss].contains { $0.answersInBackground })
    }

    @Test func groupAndJobLinksAreParsed() {
        #expect(NotificationLink.parse(URL(string: "hermes://room?id=room-1")!) == .room(id: "room-1"))
        #expect(NotificationLink.parse(URL(string: "hermes://schedule?job=j1&profile=atlas")!) == .schedule(job: "j1"))
        #expect(NotificationLink.parse(URL(string: "hermes://chat?session=s1")!) == nil)
        #expect(NotificationLink.parse(URL(string: "hermes://room")!) == nil)
        #expect(NotificationLink.parse(URL(string: "https://room?id=x")!) == nil)
    }
}

@Suite("Notification router")
@MainActor
struct NotificationRouterTests {
    private let chat = NotificationPayload(
        event: .finished, session: "s1", profile: "atlas", server: "srv-1", url: URL(string: "hermes://chat?session=s1&profile=atlas")
    )

    @Test func aTapLeavesItsLinkUntilTheShellTakesIt() async {
        let router = NotificationRouter()
        await router.handle(.open, payload: chat)
        #expect(router.pending == NotificationRouter.Link(url: chat.url!, server: "srv-1"))
        #expect(router.take()?.url == chat.url)
        #expect(router.take() == nil && router.pending == nil)
    }

    @Test func aDismissalAndAForeignNotificationDoNothing() async {
        let router = NotificationRouter()
        await router.handle(.dismiss, payload: chat)
        await router.handle(.open, payload: nil)
        #expect(router.pending == nil)
    }

    @Test func answersGoToTheBridge() async {
        let router = NotificationRouter()
        var seen: [(NotificationCommand, NotificationPayload)] = []
        router.handleAnswer = { command, payload in seen.append((command, payload)) }
        await router.handle(.allowOnce, payload: chat)
        await router.handle(.choice(1), payload: chat)
        #expect(seen.map(\.0) == [.allowOnce, .choice(1)] && seen.allSatisfy { $0.1 == chat })
        #expect(router.pending == nil, "an answer does not open the app")
    }

    @Test func theChatInFrontIsNotShownTheOthersAre() {
        let router = NotificationRouter()
        router.isInFront = { $0.session == "s1" }
        #expect(router.presentation(for: chat).isEmpty)
        var other = chat
        other.session = "s2"
        #expect(router.presentation(for: other) == [.banner, .list, .sound, .badge])
        #expect(router.presentation(for: nil) == [.banner, .list, .sound, .badge])
    }

    @Test func withNothingInFrontEverythingIsShown() {
        let router = NotificationRouter()
        #expect(router.presentation(for: chat) == [.banner, .list, .sound, .badge])
    }

    private func request(_ identifier: String, event: String, session: String = "s1") -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.userInfo = ["hermes": ["event": event, "session": session]]
        return UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
    }

    /// The push arrived while the chat was in front and the user left a moment later: it must not be lost.
    @Test func anApprovalSwallowedForTheChatInFrontIsHeldForTheMomentTheAppLeaves() {
        let router = NotificationRouter()
        router.isInFront = { $0.session == "s1" }
        let now = Date(timeIntervalSince1970: 1000)
        #expect(router.present(request("a", event: "needs_input"), now: now).isEmpty)
        #expect(router.present(request("b", event: "finished"), now: now).isEmpty, "swallowed too, and not held: the reply is on screen")
        #expect(router.present(request("c", event: "needs_input", session: "s2"), now: now) == [.banner, .list, .sound, .badge])
        #expect(router.takeHeld(now: now.addingTimeInterval(5)).map(\.identifier) == ["a"])
        #expect(router.takeHeld(now: now.addingTimeInterval(5)).isEmpty, "held requests are taken once")
    }

    @Test func aRequestPostedAgainIsShownEvenForTheChatInFront() {
        let router = NotificationRouter()
        router.isInFront = { _ in true }
        let content = UNMutableNotificationContent()
        content.userInfo = ["hermes": ["event": "needs_input", "session": "s1"], NotificationPayload.repostedKey: true]
        let again = UNNotificationRequest(identifier: "a", content: content, trigger: nil)
        #expect(router.present(again) == [.banner, .list, .sound, .badge], "the app is leaving: it may still count as open for a moment")
        #expect(router.takeHeld().isEmpty, "and it is not held a second time")
    }

    @Test func aHeldRequestExpires() {
        let router = NotificationRouter()
        router.isInFront = { _ in true }
        let now = Date(timeIntervalSince1970: 1000)
        _ = router.present(request("a", event: "needs_input"), now: now)
        #expect(router.takeHeld(now: now.addingTimeInterval(NotificationRouter.holdLimit + 1)).isEmpty)
    }
}

@Suite("Open chat tracker")
@MainActor
struct OpenChatTrackerTests {
    private final class Screen {
        var id: String?
        init(_ id: String?) { self.id = id }
    }

    @Test func aScreenIsOpenWhileItIsShown() {
        let tracker = OpenChatTracker()
        let screen = Screen("s1")
        var changes = 0
        tracker.onChange = { changes += 1 }
        tracker.shown(screen) { [weak screen] in screen?.id }
        #expect(tracker.isOpen("s1") && tracker.openIDs == ["s1"] && changes == 1)
        tracker.hidden(screen)
        #expect(!tracker.isOpen("s1") && changes == 2)
        tracker.hidden(screen)
        #expect(changes == 2, "a screen that was not shown changes nothing")
    }

    @Test func aNewChatBecomesOpenWhenItLearnsItsId() {
        let tracker = OpenChatTracker()
        let screen = Screen(nil)
        var shownIDs: [String] = []
        tracker.onShown = { shownIDs.append($0) }
        tracker.shown(screen) { [weak screen] in screen?.id }
        #expect(tracker.openIDs.isEmpty && shownIDs.isEmpty)
        screen.id = "s9"
        tracker.changed()
        #expect(tracker.openIDs == ["s9"] && shownIDs == ["s9"])
    }

    @Test func aScreenThatWasFreedIsNoLongerOpen() {
        let tracker = OpenChatTracker()
        var screen: Screen? = Screen("s1")
        tracker.shown(screen!) { [weak screen] in screen?.id }
        screen = nil
        #expect(tracker.openIDs.isEmpty)
    }

    @Test func severalScreensAreListedOnceEachInOrder() {
        let tracker = OpenChatTracker()
        let a = Screen("b"), b = Screen("a"), c = Screen("a")
        for screen in [a, b, c] { tracker.shown(screen) { [weak screen] in screen?.id } }
        #expect(tracker.openIDs == ["a", "b"])
    }
}

@Suite("Notification settings state")
@MainActor
struct NotificationSettingsStateTests {
    @Test func theStatusRowOffersWhatTheStateAllows() {
        func state(_ availability: NotificationAvailability, _ permission: NotificationPermission) -> NotificationAvailabilityState {
            NotificationAvailabilityState(availability: availability, permission: permission)
        }
        #expect(state(.unavailable, .allowed).text == "Not available on this server" && state(.unavailable, .allowed).action == nil)
        #expect(state(.notReady(problems: []), .allowed).text == "Not set up on this server")
        #expect(!state(.unavailable, .notDetermined).switchesWork && !state(.unknown, .allowed).switchesWork)
        #expect(state(.ready, .notDetermined).action == .turnOn && state(.ready, .notDetermined).text == "Not turned on yet")
        #expect(state(.ready, .denied).action == .openSettings && state(.ready, .denied).text == "Off in the iOS Settings app")
        #expect(state(.ready, .allowed).action == nil && state(.ready, .allowed).text == "On" && state(.ready, .allowed).switchesWork)
    }

    @Test func preferencesCarryTheFourSwitchesAndDefaultToOn() {
        let defaults = TestDefaults.make()
        let preferences = Preferences(defaults: defaults)
        #expect(preferences.notificationEvents == NotificationEventPreferences())
        preferences.notifyFinished = false
        preferences.notifySchedule = false
        let stored = Preferences(defaults: defaults).notificationEvents
        #expect(stored == .init(needsInput: true, finished: false, otherClient: true, schedule: false))
        #expect(NotificationEventPreferences(needsInput: false, finished: false, otherClient: false, schedule: false).isAllOff)
    }
}
