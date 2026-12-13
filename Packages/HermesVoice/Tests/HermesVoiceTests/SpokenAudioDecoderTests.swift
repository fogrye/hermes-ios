import Foundation
import HermesCore
import Testing

@testable import HermesVoice

struct SpokenAudioDecoderTests {
    @Test func decodesWAVToMonoS16LEAtTheFileRate() throws {
        let samples = (0..<1_600).map { Float(sin(Double($0) / 16 * 2 * .pi)) * 0.5 }
        let wav = PCM.wav(pcm: PCM.s16le(from: samples), sampleRate: 16_000)
        let decoded = try SpokenAudioDecoder.decode(SpokenAudio(data: wav, mimeType: "audio/wav"))
        #expect(decoded.sampleRate == 16_000)
        #expect(decoded.pcm.count == 1_600 * 2)
        let roundTrip = PCM.floats(fromS16LE: decoded.pcm)
        #expect(abs(roundTrip[4] - samples[4]) < 0.01)
    }

    @Test func ignoresMIMEParametersAndRejectsUnknownTypes() throws {
        #expect(try SpokenAudioDecoder.fileExtension(forMIMEType: "audio/mpeg; charset=binary") == "mp3")
        #expect(throws: SpokenAudioError.unsupportedType("audio/ogg")) {
            try SpokenAudioDecoder.decode(SpokenAudio(data: Data([0, 1]), mimeType: "audio/ogg"))
        }
    }
}
