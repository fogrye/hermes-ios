import HermesChat
import HermesCore
import SwiftUI
import Testing
import UIKit
@testable import Hermes

/// The row on screen, and so its hold menu, is made from the item the transcript has now. UIKit can put a reconfigured row
/// into a cell it does not show (seen on iOS 27: a send after a turn with a tool call), which left "Edit & Resend" tappable
/// while a reply ran; that state is made by hand here, the end to end proof is `UXSendTests` editAndResendWhileStreaming.
@MainActor
@Suite("Transcript hold menu", .serialized)
struct TranscriptMenuTests {
    private typealias Host = TranscriptControllerTests.Host

    private static func user(_ id: String, canRewind: Bool) -> TranscriptCellItem {
        TranscriptCellItem(
            id: id, gap: 10,
            content: .row(
                .user(UserMessage(id: id, text: "short hello \(id)", delivery: .sent)), expansion: [], isAnswering: false,
                offersRetry: false, animatesIn: false, canRewind: canRewind
            )
        )
    }

    private static func turn(canRewind: Bool, replies: Int) -> [TranscriptCellItem] {
        [user("u1", canRewind: canRewind)] + TranscriptControllerTests.blocks(0..<replies)
    }

    private static func cell(_ host: Host, _ id: String) throws -> TranscriptCollectionCell {
        try #require(host.collection.visibleCells.compactMap { $0 as? TranscriptCollectionCell }.first { $0.boundID == id })
    }

    @Test func aRowThatWasLeftWithAnOldItemIsMadeAgainByTheNextUpdate() async throws {
        let host = try Host(items: Self.turn(canRewind: true, replies: 1))
        await host.settle()
        host.update(Self.turn(canRewind: false, replies: 1))
        await host.settle()
        // What the device did: the cell on screen still holds what it was made from before.
        let stale = try Self.cell(host, "u1")
        stale.shownItem = Self.user("u1", canRewind: true)
        host.update(Self.turn(canRewind: false, replies: 2))
        #expect(try Self.cell(host, "u1").shownItem == Self.user("u1", canRewind: false))
        host.close()
    }

    @Test func theRowOnScreenFollowsATurnThatStartsAndEnds() async throws {
        let host = try Host(items: Self.turn(canRewind: true, replies: 1))
        await host.settle()
        for (canRewind, replies) in [(false, 2), (true, 2)] {
            host.update(Self.turn(canRewind: canRewind, replies: replies))
            await host.settle()
            #expect(try Self.cell(host, "u1").shownItem == Self.user("u1", canRewind: canRewind))
        }
        host.close()
    }
}
