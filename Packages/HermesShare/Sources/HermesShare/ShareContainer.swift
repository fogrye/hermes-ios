import Foundation

/// The folder of the App Group the app and the Share extension use. Holds no secret: the signed-in account stays in the
/// app's Keychain item, the extension only ever sees the snapshot below and the files a share staged.
///
///     Share/context.json     what the app last knew (signed in, agents, recent chats); written by the app
///     Share/Avatars/         one small PNG per agent; written by the app
///     Share/Pending/<id>/    a share waiting for the app: `manifest.json` + the staged files; written by the extension
///     Share/Claimed/<id>/    a share the app took over and is loading (deleted when it has)
public struct ShareContainer: Sendable {
    /// App Group of the app, the widget and the Share extension (`project.yml`, every entitlements file).
    public static let appGroup = "group.xyz.kuvshynov.hermes"

    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// The App Group's folder; `nil` when the group is not available to this process (an unsigned build).
    public static func live() -> Self? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
            .map { Self(root: $0.appendingPathComponent("Share", isDirectory: true)) }
    }

    public var contextFile: URL { root.appendingPathComponent("context.json") }
    public var avatars: URL { root.appendingPathComponent("Avatars", isDirectory: true) }
    public var pending: URL { root.appendingPathComponent("Pending", isDirectory: true) }
    public var claimed: URL { root.appendingPathComponent("Claimed", isDirectory: true) }
}

/// The limits of what the sheet takes. The app checks again when it loads a file (`AttachmentLoader`).
public enum ShareLimits {
    /// Attachments in one share.
    public static let maxAttachments = 10
    /// Per-file limit, the one the composer enforces.
    public static let maxFileSize = 25 * 1_048_576
    /// Shared text longer than this is attached as a text file instead of landing in the message field.
    public static let maxInlineTextLength = 20_000
    /// A share nobody opened goes after this long.
    public static let pendingLifetime: TimeInterval = 3 * 24 * 3600
}
