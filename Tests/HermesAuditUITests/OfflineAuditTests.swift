import XCTest

/// The screens with the dashboard stopped: the script stops it before this class runs. The app launches signed in from
/// the account and caches the online run left (no reset, no token), so what shows is what a phone that lost the server shows.
@MainActor
final class OfflineAuditTests: AuditCase {
    private func launchOffline() {
        launch(signedIn: true, reset: false)
        XCTAssertTrue(element("chats.list").waitForExistence(timeout: 30), "the cached chat list did not appear offline")
        pause(2.5)
    }

    func testOfflineLists() throws {
        expect("offline-chats-list", "offline-chats-toast", "offline-bots", "offline-schedules", "offline-settings")
        launchOffline()
        inBothOrientations {
            popToRoot("chats.list")
            openTab("chats")
            scrollToTop(rowPrefix: "chat.row.")
            // A pull to refresh asks the dashboard again: the failure shows as a toast.
            let list = element("chats.list")
            scroll(up: false, fast: false, in: list)
            pause(1.2)
            snap("offline-chats-toast", settle: 0.2)
            pause(4)
            snap("offline-chats-list")
            openTab("bots")
            snap("offline-bots")
            openTab("scheduled")
            snap("offline-schedules")
            openTab("settings")
            snap("offline-settings")
            openTab("chats")
        }
    }

    func testOfflineChats() throws {
        expect("offline-chat-cached", "offline-chat-unavailable", "offline-chat-send")
        launchOffline()
        inBothOrientations {
            openChat("long answer")
            jumpToEnd()
            snap("offline-chat-cached")
            popToRoot("chats.list")
            openChat("never opened")
            XCTAssertTrue(
                element("chat.offline").waitForExistence(timeout: 15), "the unopened chat did not say it is unavailable offline"
            )
            snap("offline-chat-unavailable")
            popToRoot("chats.list")
            startNewChat()
            send("hello while offline")
            pause(3)
            snap("offline-chat-send")
            popToRoot("chats.list")
        }
    }

    func testOfflineSheets() throws {
        expect("offline-artifacts", "offline-files", "offline-projects", "offline-room")
        launchOffline()
        inBothOrientations {
            openChat("long answer")
            chatMenu("artifacts")
            pause(2.0)
            snap("offline-artifacts")
            closeSheet()
            chatMenu("files")
            pause(3.0)
            snap("offline-files")
            closeSheet()
            popToRoot("chats.list")
            scrollToTop()
            tap(element("chats.projects"), "the projects button")
            pause(3.0)
            snap("offline-projects")
            popToRoot("chats.list")
            openTab("bots")
            let row = app.elements(withIdentifierPrefix: "room.row.").firstMatch
            if tapIfPresent(row, timeout: 3) {
                pause(3.0)
                snap("offline-room")
                popToRoot("bots.list")
            } else {
                defect("no cached group chat row offline (the online run creates it)")
                snap("offline-room")
            }
            openTab("chats")
        }
    }
}
