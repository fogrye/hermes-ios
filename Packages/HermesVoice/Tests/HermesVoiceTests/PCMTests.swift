import Foundation
import Testing

@testable import HermesVoice

struct PCMTests {
    @Test func roundTripStaysWithinOneStep() {
        let samples: [Float] = [0, 0.5, -0.5, 0.25, -0.999, 0.123_456]
        let decoded = PCM.floats(fromS16LE: PCM.s16le(from: samples))
        #expect(decoded.count == samples.count)
        for (original, back) in zip(samples, decoded) {
            #expect(abs(original - back) <= 1.0 / 32768)
        }
    }

    @Test func extremesAndClamping() {
        let data = PCM.s16le(from: [1, -1, 2, -3])
        #expect(Array(data) == [0xFF, 0x7F, 0x00, 0x80, 0xFF, 0x7F, 0x00, 0x80])
        #expect(PCM.floats(fromS16LE: Data([0x00, 0x80])) == [-1])
        #expect(PCM.floats(fromS16LE: Data([0x00, 0x40])) == [0.5])
    }

    @Test func oddTrailingByteIsIgnoredWhenDecoding() {
        #expect(PCM.floats(fromS16LE: Data([0x00, 0x40, 0x7F])) == [0.5])
        #expect(PCM.floats(fromS16LE: Data()).isEmpty)
    }

    @Test func byteCarryJoinsAnOddByteWithTheNextChunk() {
        var carry = PCMByteCarry()
        #expect(carry.align(Data([1, 2, 3])) == Data([1, 2]))
        #expect(carry.align(Data([4])) == Data([3, 4]))
        #expect(carry.align(Data([5])) == Data())
        carry.reset()
        #expect(carry.align(Data([6, 7])) == Data([6, 7]))
    }

    @Test func byteCarryNeverEmitsAnOddChunk() {
        var carry = PCMByteCarry()
        var total = 0
        for size in [1, 3, 5, 2, 7, 1] {
            let aligned = carry.align(Data(repeating: 9, count: size))
            #expect(aligned.count.isMultiple(of: 2))
            total += aligned.count
        }
        #expect(total == 18)
    }

    @Test func wavHeaderDescribesMono16BitPCM() {
        let pcm = Data([1, 2, 3, 4, 5, 6])
        let wav = PCM.wav(pcm: pcm, sampleRate: 16000)
        #expect(wav.count == 44 + pcm.count)
        #expect((String(bytes: wav[0..<4], encoding: .utf8) ?? "") == "RIFF")
        #expect((String(bytes: wav[8..<16], encoding: .utf8) ?? "") == "WAVEfmt ")
        #expect((String(bytes: wav[36..<40], encoding: .utf8) ?? "") == "data")
        #expect(Self.int(wav, 4, 4) == 36 + pcm.count)
        #expect(Self.int(wav, 16, 4) == 16)
        #expect(Self.int(wav, 20, 2) == 1)
        #expect(Self.int(wav, 22, 2) == 1)
        #expect(Self.int(wav, 24, 4) == 16000)
        #expect(Self.int(wav, 28, 4) == 32000)
        #expect(Self.int(wav, 32, 2) == 2)
        #expect(Self.int(wav, 34, 2) == 16)
        #expect(Self.int(wav, 40, 4) == pcm.count)
        #expect(wav.suffix(6) == pcm)
    }

    private static func int(_ data: Data, _ offset: Int, _ width: Int) -> Int {
        (0..<width).reduce(0) { $0 | Int(data[data.startIndex + offset + $1]) << (8 * $1) }
    }
}
