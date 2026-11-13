import HermesCore
import SwiftUI
import Testing
import UIKit

@testable import Hermes

/// The file browser on a phone on its side (the small phone's window is 390 pt tall): the rows get the height.
@MainActor
struct FileRowCompactTests {
    private func contentHeight(of entry: FileEntry) -> CGFloat {
        let controller = UIHostingController(rootView: FileRowView(entry: entry))
        return controller.sizeThatFits(in: CGSize(width: 700, height: CGFloat.greatestFiniteMagnitude)).height
    }

    @Test("six rows fit under the navigation bar on the smallest phone on its side")
    func sixRows() {
        let file = FileEntry(name: "notes.txt", path: "/tmp/notes.txt", isDirectory: false, size: 24, modified: Date())
        let folder = FileEntry(name: "src", path: "/tmp/src", isDirectory: true, size: nil, modified: Date())
        let insets = FileRowView.compactInsets
        for entry in [file, folder] {
            let row = contentHeight(of: entry) + insets.top + insets.bottom
            // 390 pt less the bar (about 52 pt: the path and the filter are in it, not under it).
            #expect(row * 6 <= 390 - 52, "a row is \(row) pt: six of them do not fit")
        }
    }

    @Test("the compact insets keep the row's side margins")
    func sideMargins() {
        #expect(FileRowView.compactInsets.leading == 16)
        #expect(FileRowView.compactInsets.trailing == 16)
    }
}
