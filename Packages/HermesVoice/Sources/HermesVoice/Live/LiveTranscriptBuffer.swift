import Foundation

/// The live transcript: bounded, with the recent window handed to a delegation and the user's latest words.
public struct LiveTranscriptBuffer: Sendable {
    public private(set) var fragments: [LiveTranscriptFragment] = []
    private let maxCount: Int
    private let keepCount: Int
    private let windowMs: Int
    private let maxWindowFragments: Int

    public init(tuning: VoiceTuning = .standard) {
        maxCount = tuning.liveBufferMax
        keepCount = tuning.liveBufferKeep
        windowMs = tuning.liveContextWindow.liveMilliseconds
        maxWindowFragments = tuning.liveContextFragments
    }

    public mutating func append(_ fragment: LiveTranscriptFragment) {
        fragments.append(fragment)
        if fragments.count > maxCount {
            fragments.removeFirst(fragments.count - keepCount)
        }
    }

    /// Recent conversation, oldest first, bounded by time and count.
    public func contextWindow() -> [LiveTranscriptFragment] {
        guard let last = fragments.last else { return [] }
        let floor = last.endMs - windowMs
        return Array(fragments.filter { $0.endMs >= floor }.suffix(maxWindowFragments))
    }

    /// The user's latest run of fragments: what they said last, whatever the voice said after it.
    public var userRun: String {
        guard let last = fragments.lastIndex(where: { $0.speaker == .user }) else { return "" }
        var run: [String] = []
        for fragment in fragments[...last].reversed() {
            if fragment.speaker != .user { break }
            run.append(fragment.text)
        }
        return run.reversed().joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension Duration {
    var liveMilliseconds: Int {
        Int(components.seconds) * 1000 + Int(components.attoseconds / 1_000_000_000_000_000)
    }
}
