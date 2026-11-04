import Foundation
import Observation

// Shared contract between HermesMedia (device implementations) and the app (composer view model + test fakes).
// Do not change these declarations without coordinating with every consumer.

/// A finished voice note on disk.
public struct RecordedAudio: Hashable, Sendable {
    public var url: URL
    public var duration: TimeInterval
    /// MIME type of the file at `url` (e.g. `audio/mp4` for AAC in an .m4a container).
    public var mimeType: String

    public init(url: URL, duration: TimeInterval, mimeType: String) {
        self.url = url
        self.duration = duration
        self.mimeType = mimeType
    }
}

/// Push-to-talk recorder for dictation. Implementations are `@Observable`, so views can read `level`/`elapsed` live.
@MainActor
public protocol VoiceRecording: AnyObject {
    var isRecording: Bool { get }
    /// Smoothed input level in 0…1, updated ~20×/s while recording.
    var level: Float { get }
    /// Seconds since `start()`.
    var elapsed: TimeInterval { get }
    /// Requests microphone permission on first use. Throws `DictationError`.
    func start() async throws
    /// Finishes the file. Throws `DictationError.noSpeechDetected` for empty/near-silent recordings.
    func stop() async throws -> RecordedAudio
    /// Stops and deletes the file.
    func cancel()
}

/// Turns a voice note into text.
public protocol SpeechTranscribing: Sendable {
    func transcribe(_ audio: RecordedAudio) async throws -> String
}

public enum DictationError: Error, Equatable, Sendable {
    case microphonePermissionDenied
    case noMicrophone
    case noSpeechDetected
    /// The engine cannot run here (no on-device model for the locale, no server STT provider…).
    case transcriptionUnavailable(String)
    case failed(String)
}

/// A file or photo picked in the composer, ready to upload.
public struct PendingAttachment: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case image
        case file
    }

    public var id: UUID
    public var kind: Kind
    /// Upload bytes (images already downscaled/re-encoded).
    public var data: Data
    public var filename: String
    public var mimeType: String
    /// Small JPEG for chips and the optimistic transcript bubble.
    public var thumbnail: Data?

    public init(id: UUID = UUID(), kind: Kind, data: Data, filename: String, mimeType: String, thumbnail: Data? = nil) {
        self.id = id
        self.kind = kind
        self.data = data
        self.filename = filename
        self.mimeType = mimeType
        self.thumbnail = thumbnail
    }
}
