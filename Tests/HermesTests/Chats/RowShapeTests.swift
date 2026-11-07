import Foundation
import HermesCore
import SwiftUI
import Testing
@testable import Hermes

/// A list row keeps the number of lines it was drawn with for as long as it is on screen: data that arrives later changes
/// its text, never its height (AGENTS.md: nothing the user looks at changes size on its own).
@MainActor
struct RowShapeTests {
    private let size = DynamicTypeSize.large

    /// What a list does with a row: draw it (the body asks for its shape), then show it.
    private func draw(
        _ book: RowShapes<String, SessionRowShape>, _ id: String, ideal: SessionRowShape, appears: Bool = true
    ) -> SessionRowShape {
        let shape = book.shape(for: id, size: size) { ideal }
        if appears { book.appeared(id, size: size) }
        return shape
    }

    @Test func aRowDrawnWithoutAPreviewKeepsItsLinesWhenOneArrivesWhileItIsOnScreen() {
        let book = RowShapes<String, SessionRowShape>()
        let first = draw(book, "a", ideal: SessionRowShape(title: 1, subtitle: 0))
        // The prefetch lands: the better data wants two lines, the row is on screen and keeps its none.
        let later = draw(book, "a", ideal: SessionRowShape(title: 1, subtitle: 2))
        #expect(first == later)
        #expect(later.subtitle == 0)
    }

    @Test func aRowDrawnWithTwoLinesKeepsThemWhenTheBetterPreviewIsShort() {
        let book = RowShapes<String, SessionRowShape>()
        _ = draw(book, "a", ideal: SessionRowShape(title: 1, subtitle: 2))
        #expect(draw(book, "a", ideal: SessionRowShape(title: 1, subtitle: 1)).subtitle == 2)
    }

    @Test func aRowThatLeftTheScreenTakesItsShapeFromTheDataOfItsNextDrawing() {
        let book = RowShapes<String, SessionRowShape>()
        _ = draw(book, "a", ideal: SessionRowShape(title: 1, subtitle: 0))
        book.disappeared("a", size: size)
        #expect(!book.isPinned("a", size: size))
        #expect(draw(book, "a", ideal: SessionRowShape(title: 1, subtitle: 2)).subtitle == 2)
    }

    @Test func aRowDrawnButNotYetOnScreenFollowsItsData() {
        let book = RowShapes<String, SessionRowShape>()
        _ = draw(book, "a", ideal: SessionRowShape(title: 1, subtitle: 0), appears: false)
        // Prefetched rows below the fold are drawn again as data lands, and nobody sees it.
        #expect(draw(book, "a", ideal: SessionRowShape(title: 1, subtitle: 2), appears: false).subtitle == 2)
        book.appeared("a", size: size)
        #expect(draw(book, "a", ideal: SessionRowShape(title: 1, subtitle: 1)).subtitle == 2, "what was drawn last is what stays")
    }

    @Test func rowsAreIndependentOfEachOther() {
        let book = RowShapes<String, SessionRowShape>()
        _ = draw(book, "a", ideal: SessionRowShape(title: 1, subtitle: 1))
        _ = draw(book, "b", ideal: SessionRowShape(title: 1, subtitle: 2))
        book.disappeared("a", size: size)
        #expect(draw(book, "b", ideal: SessionRowShape(title: 1, subtitle: 0)).subtitle == 2)
        #expect(draw(book, "a", ideal: SessionRowShape(title: 1, subtitle: 0)).subtitle == 0)
    }

    @Test func aNewTextSizeIsANewRow() {
        let book = RowShapes<String, SessionRowShape>()
        _ = draw(book, "a", ideal: SessionRowShape(title: 1, subtitle: 1))
        let large = book.shape(for: "a", size: .accessibility3) { SessionRowShape(title: 2, subtitle: 3) }
        #expect(large == SessionRowShape(title: 2, subtitle: 3))
    }

    // MARK: Measuring

    @Test func aShortTextTakesOneLineAndALongOneTakesTwo() {
        let font = RowText.subheadline()
        #expect(RowText.lines("Done.", font: font, width: 300, limit: 2) == 1)
        let long = String(repeating: "The migration finished without errors and the tests pass. ", count: 4)
        #expect(RowText.lines(long, font: font, width: 300, limit: 2) == 2)
        #expect(RowText.lines(long, font: font, width: 300, limit: 3) == 3)
    }

    @Test func noTextTakesNoLines() {
        #expect(RowText.lines("", font: RowText.subheadline(), width: 300, limit: 2) == 0)
    }

    @Test func theSameTextWrapsLaterAtAWiderWidth() {
        let font = RowText.subheadline()
        let text = "Plan three days in Lisbon with kids and a rental car, please"
        #expect(RowText.lines(text, font: font, width: 160, limit: 4) > RowText.lines(text, font: font, width: 600, limit: 4))
    }
}

/// The previews survive a launch and a finished turn updates them at once.
@MainActor
struct ChatPreviewLifecycleTests {
    private let key = SessionKey(id: "s1", profile: nil)

    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("hermes-previews-\(UUID().uuidString)", isDirectory: true)
    }

    @Test func savedPreviewsFillTheStoreBeforeAnyRowIsDrawn() {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let persistence = ChatPreviewPersistence(server: "https://hermes.example", directory: dir)
        persistence.save([
            PersistedPreview(
                key: key, text: "Done. The test passes now.", fromUser: false, lastActive: Date(timeIntervalSince1970: 100), messageCount: 4
            ),
        ])
        let cache = TranscriptCache(persistence: ChatPreviewPersistence(server: "https://hermes.example", directory: dir))
        #expect(cache.previews.preview(for: key) == ChatPreview(text: "Done. The test passes now.", fromUser: false))
    }

    @Test func anotherServerHasItsOwnPreviews() {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        ChatPreviewPersistence(server: "https://a.example", directory: dir).save([
            PersistedPreview(key: key, text: "A", fromUser: false, lastActive: nil, messageCount: 1),
        ])
        let other = TranscriptCache(persistence: ChatPreviewPersistence(server: "https://b.example", directory: dir))
        #expect(other.previews.preview(for: key) == nil)
    }

    @Test func theFileIsBounded() {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let persistence = ChatPreviewPersistence(server: "https://hermes.example", directory: dir)
        let many = (0..<(ChatPreviewPersistence.limit + 50)).map {
            PersistedPreview(key: SessionKey(id: "s\($0)", profile: nil), text: "t", fromUser: false, lastActive: nil, messageCount: 1)
        }
        persistence.save(many)
        #expect(persistence.load().count == ChatPreviewPersistence.limit)
    }

    @Test func aFinishedTurnSetsThePreviewAndTheNextListKeepsIt() {
        let cache = TranscriptCache()
        let before = Date(timeIntervalSince1970: 100)
        let after = Date(timeIntervalSince1970: 200)
        cache.sessionsListed([SessionSummary(id: "s1", messageCount: 2, lastActive: before)])
        cache.noteLastMessage(ChatPreview(text: "All done.", fromUser: false), for: key)
        #expect(cache.previews.preview(for: key)?.text == "All done.")
        let changed = cache.sessionsListed([SessionSummary(id: "s1", messageCount: 4, lastActive: after)])
        #expect(changed.isEmpty, "the list that follows the turn is not a change the preview has to be dropped for")
        // A later change from elsewhere is one again.
        let later = cache.sessionsListed([SessionSummary(id: "s1", messageCount: 5, lastActive: after.addingTimeInterval(60))])
        #expect(later == [key])
    }
}
