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
        _ book: RowShapes<String, SessionRowShape>,
        _ id: String,
        ideal: SessionRowShape,
        appears: Bool = true,
        settled: Bool = true
    ) -> SessionRowShape {
        let shape = book.shape(for: id, size: size, settled: settled) { ideal }
        if appears { book.appeared(id, size: size) }
        return shape
    }

    @Test func aRowDrawnWithoutAPreviewKeepsItsLinesWhenOneArrivesWhileItIsOnScreen() {
        let book = RowShapes<String, SessionRowShape>()
        let first = draw(book, "a", ideal: SessionRowShape(title: 1, subtitle: 0))
        // Other data arrives: the row is on screen and keeps its none.
        let later = draw(book, "a", ideal: SessionRowShape(title: 1, subtitle: 2))
        #expect(first == later)
        #expect(later.subtitle == 0)
    }

    @Test func aRotationDecidesTheLinesAgainAtTheNewWidthAndPinsThem() {
        var width: CGFloat = 393
        let book = RowShapes<String, SessionRowShape>(width: { width })
        #expect(draw(book, "a", ideal: SessionRowShape(title: 1, subtitle: 2)).subtitle == 2)
        // The same width again: the pinned shape holds against new data.
        #expect(draw(book, "a", ideal: SessionRowShape(title: 1, subtitle: 1)).subtitle == 2)
        // The phone turns: the text needs one line at 852 pt, and the row follows it ...
        width = 852
        #expect(draw(book, "a", ideal: SessionRowShape(title: 1, subtitle: 1)).subtitle == 1)
        // ... and keeps that, while it is on screen at the new width.
        #expect(draw(book, "a", ideal: SessionRowShape(title: 1, subtitle: 2)).subtitle == 1)
        #expect(book.isPinned("a", size: size))
        width = 393
        #expect(draw(book, "a", ideal: SessionRowShape(title: 1, subtitle: 2)).subtitle == 2)
    }

    @Test func aRowDecidedFromPlaceholderDataIsWorkedOutAgainWhenTheRealDataLandsAndThenKept() {
        let book = RowShapes<String, SessionRowShape>()
        #expect(draw(book, "a", ideal: SessionRowShape(title: 1, subtitle: 1), settled: false).subtitle == 1)
        #expect(!book.isPinned("a", size: size))
        // The last message lands while the row is on screen: two lines, and they stay.
        #expect(draw(book, "a", ideal: SessionRowShape(title: 1, subtitle: 2)).subtitle == 2)
        #expect(book.isPinned("a", size: size))
        #expect(draw(book, "a", ideal: SessionRowShape(title: 1, subtitle: 1)).subtitle == 2)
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

    private func previews(_ server: String, _ directory: URL) -> ListSnapshotPersistence<[PersistedPreview]> {
        ListSnapshotPersistence(name: "Previews", server: server, directory: directory)
    }

    @Test func savedPreviewsFillTheStoreBeforeAnyRowIsDrawn() async {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        await previews("https://hermes.example", dir).save([
            PersistedPreview(
                key: key, text: "Done. The test passes now.", fromUser: false, lastActive: Date(timeIntervalSince1970: 100), messageCount: 4
            ),
        ]).value
        let cache = TranscriptCache(persistence: previews("https://hermes.example", dir))
        #expect(cache.previews.preview(for: key) == ChatPreview(text: "Done. The test passes now.", fromUser: false))
    }

    @Test func anotherServerHasItsOwnPreviews() async {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        await previews("https://a.example", dir).save([
            PersistedPreview(key: key, text: "A", fromUser: false, lastActive: nil, messageCount: 1),
        ]).value
        let other = TranscriptCache(persistence: previews("https://b.example", dir))
        #expect(other.previews.preview(for: key) == nil)
    }

    @Test func theBoundKeepsTheNewestChatsNotAnArbitraryOnes() {
        let many = (0..<(PersistedPreview.limit + 50)).map {
            PersistedPreview(
                key: SessionKey(id: "s\($0)", profile: nil), text: "t", fromUser: false,
                lastActive: $0.isMultiple(of: 7) ? nil : Date(timeIntervalSince1970: Double($0)), messageCount: 1
            )
        }
        let kept = PersistedPreview.bounded(many.shuffled())
        #expect(kept.count == PersistedPreview.limit)
        let oldestKept = kept.compactMap(\.lastActive).min()
        let droppedDates = Set(many.compactMap(\.lastActive)).subtracting(kept.compactMap(\.lastActive))
        #expect(droppedDates.allSatisfy { $0 < (oldestKept ?? .distantPast) }, "everything dropped is older than everything kept")
        #expect(kept.filter { $0.lastActive == nil }.count < many.filter { $0.lastActive == nil }.count, "undated ones go first")
        #expect(PersistedPreview.bounded(Array(many.prefix(10))).count == 10)
    }

    @Test func signingOutErasesThePreviewsAndStopsASaveThatWasWaiting() async throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let persistence = previews("https://hermes.example", dir)
        let cache = TranscriptCache(persistence: persistence, saveDelay: .milliseconds(30))
        cache.store(Fixture.history(), for: key)
        cache.removeAll()
        // The save that was waiting for its delay must not write the previews back after the erase.
        try await Task.sleep(for: .milliseconds(200))
        await persistence.cache.settled()
        #expect(persistence.load() == nil)
        #expect(persistence.cache.writesIssued == 1, "only the erase")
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
