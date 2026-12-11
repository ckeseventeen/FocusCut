import Foundation

/// PCM WAV 文件的读写。
///
/// 合成样本的假音轨要能被 `measure-sync` / `measure-cuts` 真实测量，
/// 所以必须是真的 WAV，而不是一个标记文件。
///
/// 读：支持 16 / 24 bit、任意声道数的 PCM（format tag = 1）。
/// 写：只写 24-bit 单声道——spec.md §6.1 规定 `mic.wav` 是 48kHz 24-bit PCM，
/// 合成样本不需要覆盖其他组合。
public struct PCMWaveFile: Equatable, Sendable {

    /// 采样率（Hz）。
    public let sampleRate: Int

    /// 声道数。
    public let channels: Int

    /// 位深（16 或 24）。
    public let bitsPerSample: Int

    /// 交错排列的样本值。有符号，范围 `[-2^(bits-1), 2^(bits-1)-1]`。
    public let samples: [Int32]

    public init(sampleRate: Int, channels: Int, bitsPerSample: Int, samples: [Int32]) {
        self.sampleRate = sampleRate
        self.channels = channels
        self.bitsPerSample = bitsPerSample
        self.samples = samples
    }

    /// 满幅值（正半轴最大值）。
    public var fullScale: Int32 {
        bitsPerSample == 24 ? 8_388_607 : 32_767
    }

    /// 每帧（所有声道）的字节数。
    public var bytesPerFrame: Int {
        channels * (bitsPerSample / 8)
    }

    /// 帧数（= 样本数 / 声道数）。
    public var frameCount: Int {
        channels > 0 ? samples.count / channels : 0
    }

    /// 时长（微秒）。
    public var durationUs: Int64 {
        guard sampleRate > 0 else { return 0 }
        return Int64(frameCount) * 1_000_000 / Int64(sampleRate)
    }

    // MARK: - 时间换算

    /// 微秒 → 帧号（向下取整）。
    public func frameIndex(forUs us: Int64) -> Int {
        guard us > 0 else { return 0 }
        return Int(us * Int64(sampleRate) / 1_000_000)
    }

    /// 帧号 → 该帧起点的微秒时间。
    public func us(forFrameIndex index: Int) -> Int64 {
        guard index > 0 else { return 0 }
        return Int64(index) * 1_000_000 / Int64(sampleRate)
    }

    /// 指定帧区间内的峰值（绝对值最大者）。
    ///
    /// 区间越界时自动裁剪到有效范围；空区间返回 0。
    public func peak(inFrames range: Range<Int>) -> Int32 {
        let lower = max(0, range.lowerBound)
        let upper = min(frameCount, range.upperBound)
        guard lower < upper else { return 0 }

        var peak: Int32 = 0
        for frame in lower..<upper {
            for channel in 0..<channels {
                let index = frame * channels + channel
                guard index < samples.count else { continue }
                let magnitude = samples[index] == Int32.min ? Int32.max : abs(samples[index])
                if magnitude > peak { peak = magnitude }
            }
        }
        return peak
    }

    // MARK: - 编码

    /// 编码成 WAV 字节（24-bit PCM）。
    public func encoded() -> Data {
        let bytesPerSample = bitsPerSample / 8
        let dataSize = samples.count * bytesPerSample
        var bytes = [UInt8]()
        bytes.reserveCapacity(44 + dataSize)

        func appendASCII(_ text: String) {
            bytes.append(contentsOf: Array(text.utf8))
        }
        func appendUInt32(_ value: UInt32) {
            bytes.append(UInt8(value & 0xFF))
            bytes.append(UInt8((value >> 8) & 0xFF))
            bytes.append(UInt8((value >> 16) & 0xFF))
            bytes.append(UInt8((value >> 24) & 0xFF))
        }
        func appendUInt16(_ value: UInt16) {
            bytes.append(UInt8(value & 0xFF))
            bytes.append(UInt8((value >> 8) & 0xFF))
        }

        let byteRate = UInt32(sampleRate * channels * bytesPerSample)
        let blockAlign = UInt16(channels * bytesPerSample)

        appendASCII("RIFF")
        appendUInt32(UInt32(36 + dataSize))
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendUInt32(16)
        appendUInt16(1)
        appendUInt16(UInt16(channels))
        appendUInt32(UInt32(sampleRate))
        appendUInt32(byteRate)
        appendUInt16(blockAlign)
        appendUInt16(UInt16(bitsPerSample))
        appendASCII("data")
        appendUInt32(UInt32(dataSize))

        for sample in samples {
            if bitsPerSample == 24 {
                let clamped = max(-8_388_608, min(8_388_607, sample))
                bytes.append(UInt8(truncatingIfNeeded: clamped))
                bytes.append(UInt8(truncatingIfNeeded: clamped >> 8))
                bytes.append(UInt8(truncatingIfNeeded: clamped >> 16))
            } else {
                let clamped = max(-32_768, min(32_767, sample))
                let value = UInt16(bitPattern: Int16(clamped))
                bytes.append(UInt8(value & 0xFF))
                bytes.append(UInt8((value >> 8) & 0xFF))
            }
        }

        return Data(bytes)
    }

    // MARK: - 解码

    /// 解析 WAV 字节。
    ///
    /// - Throws: ``PCMWaveError``。
    public init(data: Data) throws {
        let bytes = [UInt8](data)
        guard bytes.count >= 44 else {
            throw PCMWaveError.truncated
        }
        guard Self.readASCII(bytes, at: 0, count: 4) == "RIFF" else {
            throw PCMWaveError.notRIFF
        }
        guard Self.readASCII(bytes, at: 8, count: 4) == "WAVE" else {
            throw PCMWaveError.notWAVE
        }

        var sampleRate = 0
        var channels = 0
        var bits = 0
        var formatTag: UInt16 = 0
        var pcmRange: Range<Int>?

        var offset = 12
        while offset + 8 <= bytes.count {
            let id = Self.readASCII(bytes, at: offset, count: 4)
            let size = Int(Self.readUInt32(bytes, at: offset + 4))
            let bodyStart = offset + 8
            guard bodyStart <= bytes.count else { break }

            if id == "fmt " {
                guard bodyStart + 16 <= bytes.count else { throw PCMWaveError.truncated }
                formatTag = Self.readUInt16(bytes, at: bodyStart)
                channels = Int(Self.readUInt16(bytes, at: bodyStart + 2))
                sampleRate = Int(Self.readUInt32(bytes, at: bodyStart + 4))
                bits = Int(Self.readUInt16(bytes, at: bodyStart + 14))
            } else if id == "data" {
                let end = min(bodyStart + size, bytes.count)
                pcmRange = bodyStart..<end
            }

            // chunk 按偶数字节对齐。
            offset = bodyStart + size + (size % 2)
        }

        guard formatTag == 1 else {
            throw PCMWaveError.unsupportedFormat(formatTag)
        }
        guard bits == 16 || bits == 24 else {
            throw PCMWaveError.unsupportedBitDepth(bits)
        }
        guard channels > 0, sampleRate > 0 else {
            throw PCMWaveError.missingFormat
        }
        guard let pcmRange else {
            throw PCMWaveError.dataChunkNotFound
        }

        let bytesPerSample = bits / 8
        let frameCount = pcmRange.count / bytesPerSample
        var samples = [Int32]()
        samples.reserveCapacity(frameCount)

        var cursor = pcmRange.lowerBound
        while cursor + bytesPerSample <= pcmRange.upperBound {
            if bits == 24 {
                let b0 = Int32(bytes[cursor])
                let b1 = Int32(bytes[cursor + 1])
                let b2 = Int32(bytes[cursor + 2])
                var value = b0 | (b1 << 8) | (b2 << 16)
                if value & 0x80_0000 != 0 { value -= 0x100_0000 }
                samples.append(value)
            } else {
                let low = Int32(bytes[cursor])
                let high = Int32(bytes[cursor + 1])
                var value = low | (high << 8)
                if value & 0x8000 != 0 { value -= 0x1_0000 }
                samples.append(value)
            }
            cursor += bytesPerSample
        }

        self.sampleRate = sampleRate
        self.channels = channels
        self.bitsPerSample = bits
        self.samples = samples
    }

    private static func readASCII(_ bytes: [UInt8], at offset: Int, count: Int) -> String {
        guard offset >= 0, offset + count <= bytes.count else { return "" }
        return String(decoding: bytes[offset..<(offset + count)], as: UTF8.self)
    }

    private static func readUInt32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= bytes.count else { return 0 }
        return UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func readUInt16(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= bytes.count else { return 0 }
        return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }
}

/// WAV 解析错误。
public enum PCMWaveError: Error, Equatable, Sendable {
    case truncated
    case notRIFF
    case notWAVE
    case unsupportedFormat(UInt16)
    case unsupportedBitDepth(Int)
    case missingFormat
    case dataChunkNotFound
}
