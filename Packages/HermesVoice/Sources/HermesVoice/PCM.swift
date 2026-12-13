import Foundation

/// Conversions between signed 16-bit little-endian mono PCM and Float32 samples.
public enum PCM {
    /// s16le → Float32 in -1…1 (`/32768`). A trailing odd byte is ignored.
    public static func floats(fromS16LE data: Data) -> [Float] {
        let count = data.count / 2
        guard count > 0 else { return [] }
        return data.withUnsafeBytes { raw -> [Float] in
            var samples = [Float]()
            samples.reserveCapacity(count)
            for index in 0..<count {
                let low = UInt16(raw[index * 2])
                let high = UInt16(raw[index * 2 + 1])
                let value = Int16(bitPattern: low | (high << 8))
                samples.append(Float(value) / 32768)
            }
            return samples
        }
    }

    /// Float32 → s16le. Samples are clamped to -1…1; positive scales by 32767, negative by 32768.
    public static func s16le(from samples: [Float]) -> Data {
        var data = Data(count: samples.count * 2)
        data.withUnsafeMutableBytes { raw in
            for (index, sample) in samples.enumerated() {
                let clamped = max(-1, min(1, sample))
                let scaled = clamped < 0 ? clamped * 32768 : clamped * 32767
                let bits = UInt16(bitPattern: Int16(scaled.rounded()))
                raw[index * 2] = UInt8(truncatingIfNeeded: bits)
                raw[index * 2 + 1] = UInt8(truncatingIfNeeded: bits >> 8)
            }
        }
        return data
    }

    /// 44-byte RIFF header + data; mono 16-bit.
    public static func wav(pcm: Data, sampleRate: Int) -> Data {
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = UInt32(sampleRate) * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let dataSize = UInt32(pcm.count)
        var header = Data()
        header.append(contentsOf: Array("RIFF".utf8))
        header.append(littleEndian: 36 + dataSize)
        header.append(contentsOf: Array("WAVE".utf8))
        header.append(contentsOf: Array("fmt ".utf8))
        header.append(littleEndian: UInt32(16))
        header.append(littleEndian: UInt16(1))
        header.append(littleEndian: channels)
        header.append(littleEndian: UInt32(sampleRate))
        header.append(littleEndian: byteRate)
        header.append(littleEndian: blockAlign)
        header.append(littleEndian: bitsPerSample)
        header.append(contentsOf: Array("data".utf8))
        header.append(littleEndian: dataSize)
        return header + pcm
    }
}

/// Carries an odd trailing byte from one chunk to the next.
public struct PCMByteCarry: Sendable {
    private var carried: UInt8?

    public init() {}

    /// Returns an even-length chunk: the carried byte (if any) is prepended and a new odd trailing byte is held back.
    public mutating func align(_ chunk: Data) -> Data {
        var bytes = Data()
        if let carried {
            bytes.append(carried)
            self.carried = nil
        }
        bytes.append(chunk)
        if bytes.count % 2 == 1 {
            carried = bytes.removeLast()
        }
        return bytes
    }

    public mutating func reset() {
        carried = nil
    }
}

private extension Data {
    mutating func append<T: FixedWidthInteger>(littleEndian value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}
