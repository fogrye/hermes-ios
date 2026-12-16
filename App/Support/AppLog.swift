import os

/// The app's loggers, one per category under one subsystem. Never log secrets: error descriptions, server URLs and
/// cookie names only.
nonisolated enum AppLog {
    static let subsystem = "xyz.kuvshynov.hermes"
    /// Sign-in, Keychain and session lifecycle.
    static let auth = Logger(subsystem: subsystem, category: "auth")
    static let pins = Logger(subsystem: subsystem, category: "pins")
    /// Live Activities (start, update, end, answers from the Lock Screen).
    static let liveActivity = Logger(subsystem: subsystem, category: "liveActivity")
    /// Sharing into Hermes from other apps (the snapshot for the share sheet, taking over a share).
    static let share = Logger(subsystem: subsystem, category: "share")
    /// Regular notifications (registration with the server's plugin, permission, answers given from a notification).
    static let notifications = Logger(subsystem: subsystem, category: "notifications")
    /// MetricKit reports (crashes, hangs, exceptions, metrics) received from iOS and kept on the device.
    static let diagnostics = Logger(subsystem: subsystem, category: "diagnostics")
}
