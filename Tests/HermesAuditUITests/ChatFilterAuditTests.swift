import XCTest

/// The Chats list under a status chip in both groupings (the folder button switches Date / Project): Waiting and Running keep
/// only matching rows under their project headers (with their own counts), and a chip that leaves nothing says so, the same
/// in both. Needs chats in several states and projects on the stack (`hermes project create`), as the lab seeds them.
@MainActor
final class ChatFilterAuditTests: AuditCase {
    func testChipsInBothGroupings() throws {
        expect("chatfilter-date-all", "chatfilter-date-waiting", "chatfilter-project-all", "chatfilter-project-waiting",
               "chatfilter-project-running", "chatfilter-project-search")
        launch()
        XCTAssertTrue(element("chats.projects").waitForExistence(timeout: 30), "the projects button is missing")
        inBothOrientations {
            popToRoot("chats.list")
            scrollToTop()
            pause(1.0)
            snap("chatfilter-date-all")
            tap(element("chats.filter.waiting"), "the Waiting chip")
            snap("chatfilter-date-waiting", settle: 1.0)
            tap(element("chats.filter.all"), "the All chip")
            tap(element("chats.projects"), "the projects button")
            snap("chatfilter-project-all", settle: 1.0)
            tap(element("chats.filter.waiting"), "the Waiting chip")
            snap("chatfilter-project-waiting", settle: 1.0)
            tap(element("chats.filter.running"), "the Running chip")
            snap("chatfilter-project-running", settle: 1.0)
            tap(element("chats.search"), "the search button")
            snap("chatfilter-project-search", settle: 1.0)
            tap(element("chats.searchClose"), "the search close button")
            tap(element("chats.filter.all"), "the All chip")
            tap(element("chats.projects"), "the projects button")
        }
    }
}
