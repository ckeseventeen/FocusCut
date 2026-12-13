import Foundation

/// 单个时间窗的 RMS 能量测量帧。
public struct RMSFrame: Equatable, Sendable {

    /// 窗口起点（源时间，微秒，含）。
    public let startUs: Int64
    /// 窗口终点（源时间，微秒，不含）。
    public let endUs: Int64
    /// 相对满幅的均方根电平（dBFS，数字静音下限为 `-120.0`）。
    public let dbfs: Double

    /// 窗口中心点（微秒）。
    public var centerUs: Int64 {
        startUs + (endUs - startUs) / 2
    }

    public init(startUs: Int64, endUs: Int64, dbfs: Double) {
        self.startUs = startUs
        self.endUs = endUs
        self.dbfs = dbfs
    }
}

/// 音频 RMS 能量包络计算（T-03 / D7）。
public enum RMSEnvelope {

    /// 数字静音的最小 dBFS（避免对 0 取对数产生 `-inf`）。
    public static let silenceFloorDbfs: Double = -120.0

    /// 对 PCM 波形计算滑动窗口 RMS 能量包络。
    ///
    /// - Parameters:
    ///   - wave: 原始 PCM 波形。
    ///   - windowUs: 窗口时长（微秒，默认取 `AppConstants.silenceFrameWindowUs`）。
    ///   - hopUs: 步进间隔（微秒，默认取 `AppConstants.silenceFrameHopUs`）。
    public static func compute(
        wave: PCMWaveFile,
        windowUs: Int64 = AppConstants.silenceFrameWindowUs,
        hopUs: Int64 = AppConstants.silenceFrameHopUs
    ) -> [RMSFrame] {
        guard wave.frameCount > 0, wave.sampleRate > 0, wave.channels > 0,
              windowUs > 0, hopUs > 0, wave.fullScale > 0 else {
            return []
        }

        let windowFrames = max(1, wave.frameIndex(forUs: windowUs))
        let hopFrames = max(1, wave.frameIndex(forUs: hopUs))
        let fullScale = Double(wave.fullScale)
        let totalFrames = wave.frameCount

        var frames: [RMSFrame] = []
        frames.reserveCapacity(totalFrames / hopFrames + 1)

        var startFrame = 0
        while startFrame < totalFrames {
            let endFrame = min(totalFrames, startFrame + windowFrames)
            let dbfs = frameDbfs(wave: wave, frameRange: startFrame..<endFrame, fullScale: fullScale)
            let startUs = wave.us(forFrameIndex: startFrame)
            let endUs = wave.us(forFrameIndex: endFrame)
            frames.append(RMSFrame(startUs: startUs, endUs: endUs, dbfs: dbfs))

            if endFrame == totalFrames { break }
            startFrame += hopFrames
        }

        return frames
    }

    /// 计算给定帧区间的 RMS dBFS（多声道取各声道均方合并）。
    static func frameDbfs(wave: PCMWaveFile, frameRange: Range<Int>, fullScale: Double) -> Double {
        let lower = max(0, frameRange.lowerBound)
        let upper = min(wave.frameCount, frameRange.upperBound)
        guard lower < upper, wave.channels > 0, fullScale > 0 else {
            return silenceFloorDbfs
        }

        var sumSquares: Double = 0
        var count = 0
        let channels = wave.channels

        for frame in lower..<upper {
            let base = frame * channels
            for ch in 0..<channels {
                let index = base + ch
                guard index < wave.samples.count else { continue }
                let normalized = Double(wave.samples[index]) / fullScale
                sumSquares += normalized * normalized
                count += 1
            }
        }

        guard count > 0 else { return silenceFloorDbfs }
        let rms = sqrt(sumSquares / Double(count))
        guard rms > 0 else { return silenceFloorDbfs }
        return max(silenceFloorDbfs, 20.0 * log10(rms))
    }

    /// 按固定桶数提取归一化波形振幅（`[0, 1]`，供时间轴展示真实声音波形）。
    public static func waveformBins(wave: PCMWaveFile, binCount: Int = 200) -> [Float] {
        guard binCount > 0, wave.frameCount > 0, wave.channels > 0, wave.fullScale > 0 else {
            return []
        }
        let fullScale = Double(wave.fullScale)
        let channels = wave.channels
        let totalFrames = wave.frameCount
        var bins = [Float]()
        bins.reserveCapacity(binCount)

        for bin in 0..<binCount {
            let startFrame = bin * totalFrames / binCount
            let endFrame = max(startFrame + 1, (bin + 1) * totalFrames / binCount)
            let clampedEnd = min(totalFrames, endFrame)
            guard startFrame < clampedEnd else {
                bins.append(0)
                continue
            }
            let step = max(1, (clampedEnd - startFrame) / 32)
            var sumSq: Double = 0
            var count = 0
            var frame = startFrame
            while frame < clampedEnd {
                let sample = wave.samples[frame * channels]
                let norm = Double(sample == Int32.min ? Int32.max : abs(sample)) / fullScale
                sumSq += norm * norm
                count += 1
                frame += step
            }
            let rms = count > 0 ? sqrt(sumSq / Double(count)) : 0
            // 平方根压缩人声动态范围，让小音量讲话在时间轴也能看得清，真静音保持为 0。
            let compressed = rms > 0.0005 ? min(1.0, sqrt(rms)) : 0.0
            bins.append(Float(compressed))
        }
        return bins
    }
}
