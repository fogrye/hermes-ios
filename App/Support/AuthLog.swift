import os

/// Sign-in diagnostics (no secrets: error descriptions, server URLs and cookie names only).
nonisolated enum AuthLog {
    static let logger = Logger(subsystem: "xyz.kuvshynov.hermes", category: "auth")
}
