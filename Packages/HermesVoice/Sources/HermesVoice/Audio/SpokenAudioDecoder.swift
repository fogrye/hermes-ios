import AVFAudio
import Foundation
import HermesCore

public enum SpokenAudioError: Error, Equatable, Sendable {
    case unsupportedType(String)
    case unreadable
}

/// Decodes the compressed audio the server's `/api/audio/speak` returns into s16le mono PCM.
public enum SpokenAudioDecoder {
    public static func decode(_ audio: SpokenAudio) throws -> (pcm: Data, sampleRate: Double) {
        let fileExtension = try Self.fileExtension(forMIMEType: audio.mimeType)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("hermes-speech-\(UUID().uuidString)")
            .appendingPathExtension(fileExtension)
        try audio.data.write(to: url, options: .atomic)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(forReading: url)
        let frames = AVAudioFrameCount(file.length)
        guard frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else {
            throw SpokenAudioError.unreadable
        }
        try file.read(into: buffer)
        guard let pcm = PCMBufferConversion.monoS16LE(buffer), !pcm.isEmpty else { throw SpokenAudioError.unreadable }
        return (pcm, file.processingFormat.sampleRate)
    }

    static func fileExtension(forMIMEType mimeType: String) throws -> String {
        let base = mimeType.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        switch base {
        case "audio/mpeg", "audio/mp3": return "mp3"
        case "audio/wav", "audio/x-wav", "audio/wave", "audio/vnd.wave": return "wav"
        case "audio/flac", "audio/x-flac": return "flac"
        case "audio/mp4", "audio/x-m4a", "audio/m4a", "audio/aac": return "m4a"
        default: throw SpokenAudioError.unsupportedType(mimeType)
        }
    }
}

enum PCMBufferConversion {
    /// Float32 or Int16 buffer, any channel count → s16le mono (channels averaged).
    static func monoS16LE(_ buffer: AVAudioPCMBuffer) -> Data? {
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard frames > 0, channels > 0 else { return nil }
        if let float = buffer.floatChannelData {
            if channels == 1 {
                return PCM.s16le(from: Array(UnsafeBufferPointer(start: float[0], count: frames)))
            }
            var mono = [Float](repeating: 0, count: frames)
            for channel in 0..<channels {
                let samples = UnsafeBufferPointer(start: float[channel], count: frames)
                for index in 0..<frames { mono[index] += samples[index] }
            }
            let scale = 1 / Float(channels)
            return PCM.s16le(from: mono.map { $0 * scale })
        }
        if let int16 = buffer.int16ChannelData {
            let first = Array(UnsafeBufferPointer(start: int16[0], count: frames))
            return PCM.s16le(from: first.map { Float($0) / 32768 })
        }
        return nil
    }
}
