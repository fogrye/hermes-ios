import HermesMedia

extension ComposerHaptics {
    /// UIKit feedback generators from HermesMedia.
    static let live = ComposerHaptics(
        send: { Haptics.send() },
        recordStart: { Haptics.recordStart() },
        recordStop: { Haptics.recordStop() },
        success: { Haptics.success() },
        warning: { Haptics.warning() },
        selection: { Haptics.selection() }
    )
}
