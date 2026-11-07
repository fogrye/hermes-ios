import Foundation
import HermesCore
import Observation

/// How a folder's rows are ordered. Folders always come first; the key orders each group.
enum FileSortKey: String, CaseIterable, Identifiable {
    case name, modified, size

    var id: String { rawValue }

    var title: String {
        switch self {
        case .name: "Name"
        case .modified: "Date Modified"
        case .size: "Size"
        }
    }

    /// What the order is when it is not reversed: A to Z, newest first, largest first.
    var naturalOrderText: String {
        switch self {
        case .name: "A to Z"
        case .modified: "Newest First"
        case .size: "Largest First"
        }
    }

    var reversedOrderText: String {
        switch self {
        case .name: "Z to A"
        case .modified: "Oldest First"
        case .size: "Smallest First"
        }
    }
}

/// The file browser's own preferences, kept on this device (not per server: how a person likes to read folders).
@MainActor
@Observable
final class FilesPreferences {
    private enum Key {
        static let sortKey = "files.sortKey"
        static let reversed = "files.sortReversed"
        static let showsHidden = "files.showsHidden"
    }

    @ObservationIgnored private let defaults: UserDefaults

    var sortKey: FileSortKey {
        didSet { defaults.set(sortKey.rawValue, forKey: Key.sortKey) }
    }

    /// The key's order turned around.
    var isReversed: Bool {
        didSet { defaults.set(isReversed, forKey: Key.reversed) }
    }

    /// Dot-files and build folders are listed too.
    var showsHidden: Bool {
        didSet { defaults.set(showsHidden, forKey: Key.showsHidden) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        sortKey = defaults.string(forKey: Key.sortKey).flatMap(FileSortKey.init(rawValue:)) ?? .name
        isReversed = defaults.bool(forKey: Key.reversed)
        showsHidden = defaults.bool(forKey: Key.showsHidden)
    }

    /// Picking the key that is already chosen turns its order around, as the Files app does.
    func choose(_ key: FileSortKey) {
        if sortKey == key {
            isReversed.toggle()
        } else {
            sortKey = key
            isReversed = false
        }
    }
}

/// Orders and filters a folder's entries. Pure, so the rules are tested without a screen.
extension Array where Element == FileEntry {
    /// The rows a folder shows: hidden ones left out unless asked for, the `query` matched against names (case and accents
    /// ignored), folders first, then `key` in its natural order or reversed.
    nonisolated func presented(key: FileSortKey, reversed: Bool, showsHidden: Bool, query: String) -> [FileEntry] {
        let words = query.split(whereSeparator: \.isWhitespace)
        let kept = filter { entry in
            (showsHidden || !entry.isHidden) && words.allSatisfy { entry.name.localizedStandardContains($0) }
        }
        let folders = kept.filter(\.isDirectory)
        let files = kept.filter { !$0.isDirectory }
        return Self.order(folders, key: key, reversed: reversed) + Self.order(files, key: key, reversed: reversed)
    }

    nonisolated private static func order(_ entries: [FileEntry], key: FileSortKey, reversed: Bool) -> [FileEntry] {
        func byName(_ lhs: FileEntry, _ rhs: FileEntry) -> Bool {
            lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        let ordered: [FileEntry]
        switch key {
        case .name:
            ordered = entries.sorted(by: byName)
        case .modified:
            // Newest first; a row without a date goes last, and equal dates fall back to the name.
            ordered = entries.sorted { lhs, rhs in
                switch (lhs.modified, rhs.modified) {
                case let (left?, right?): left == right ? byName(lhs, rhs) : left > right
                case (_?, nil): true
                case (nil, _?): false
                case (nil, nil): byName(lhs, rhs)
                }
            }
        case .size:
            // Largest first; folders (no size) keep to their names.
            ordered = entries.sorted { lhs, rhs in
                switch (lhs.size, rhs.size) {
                case let (left?, right?): left == right ? byName(lhs, rhs) : left > right
                case (_?, nil): true
                case (nil, _?): false
                case (nil, nil): byName(lhs, rhs)
                }
            }
        }
        return reversed ? ordered.reversed() : ordered
    }
}
