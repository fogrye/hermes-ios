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
            // Group chats are read live from the gateway and kept nowhere (the Bots list has no Group Chats section without
            // the server, as the README says): the room the online run made is not offered, so there is no room to open.
            let room = app.elements(withIdentifierPrefix: "room.row.").firstMatch
            if room.waitForExistence(timeout: 3) {
                defect("a group chat row shows with the dashboard stopped: rooms are not meant to be kept offline")
            }
            snap("offline-room")
            openTab("chats")
        }
    }
}

/// Runs by itself, last of the online set and with the dashboard still up (`scripts/landscape-audit.sh`): opens the chats the
/// offline screens need, so they are in the cache when the dashboard stops. Every online test launches the app with its state
/// reset, so without this the cache holds whatever the last of them opened, and which chat that was decided whether the
/// cached chat opened offline (on the small phone it said "Not available offline" while the big phone showed the transcript).
@MainActor
final class OfflinePrimeTests: AuditCase {
    func testPrimeOfflineCache() throws {
        launch()
        openChat("long answer")
        jumpToEnd()
        // The transcript reaches the disk two seconds after it was stored, through the cache's own writer; the next launch
        // (the offline one) reads it from there.
        pause(6)
        popToRoot("chats.list")
        pause(1)
    }
}
