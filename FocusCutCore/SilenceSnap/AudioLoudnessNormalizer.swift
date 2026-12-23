import Foundation

/// 音频响度归一化与真峰值限幅处理器（P2：目标 -14 LUFS 近似响度 + -1 dBFS 防削波）。
public enum AudioLoudnessNormalizer {

    /// 归一化报告，供 CLI 或导出诊断展示。
    public struct NormalizationReport: Equatable, Sendable {
        public let inputIntegratedLufs: Double
        public let outputIntegratedLufs: Double
        public let appliedGainDb: Double
        public let outputPeakDbfs: Double

        public init(
            inputIntegratedLufs: Double,
            outputIntegratedLufs: Double,
            appliedGainDb: Double,
            outputPeakDbfs: Double
        ) {
            self.inputIntegratedLufs = inputIntegratedLufs
            self.outputIntegratedLufs = outputIntegratedLufs
            self.appliedGainDb = appliedGainDb
            self.outputPeakDbfs = outputPeakDbfs
        }
    }

    /// 估算 PCM 波形的积分响度（基于有声门控 RMS 的 LUFS 近似值）。
    public static func estimateIntegratedLufs(of wave: PCMWaveFile) -> Double {
        guard !wave.samples.isEmpty else { return -120.0 }
        let fullScale = fullScaleValue(bitsPerSample: wave.bitsPerSample)
        let windowFrames = max(1, wave.sampleRate / 10) // 100ms 窗口
        let totalFrames = wave.frameCount
        guard totalFrames > 0 else { return -120.0 }

        var activeWindowEnergies: [Double] = []
        var frame = 0
        while frame < totalFrames {
            let end = min(totalFrames, frame + windowFrames)
            var sumSq = 0.0
            var count = 0
            for f in frame..<end {
                for ch in 0..<wave.channels {
                    let s = Double(wave.samples[f * wave.channels + ch]) / fullScale
                    sumSq += s * s
                    count += 1
                }
            }
            let meanSq = sumSq / Double(max(1, count))
            let db = meanSq > 1e-12 ? (10.0 * log10(meanSq)) : -120.0
            // 绝对门控 -70 dBFS，剔除纯静音段以免拉低有效人声响度评估。
            if db > -70.0 {
                activeWindowEnergies.append(meanSq)
            }
            frame = end
        }

        guard !activeWindowEnergies.isEmpty else { return -120.0 }
        let avgEnergy = activeWindowEnergies.reduce(0.0, +) / Double(activeWindowEnergies.count)
        guard avgEnergy > 1e-12 else { return -120.0 }
        // 近似 K-weighted 偏移修正（-0.691 dB）。
        return 10.0 * log10(avgEnergy) - 0.691
    }

    /// 将波形归一化至目标响度（默认 -14 LUFS），并施加软限幅确保真峰值不超过 `truePeakLimitDbfs`。
    public static func normalize(
        _ wave: PCMWaveFile,
        targetLufs: Double = AppConstants.audioTargetLufs,
        truePeakLimitDbfs: Double = AppConstants.audioTruePeakLimitDbfs,
        maxBoostDb: Double = 18.0
    ) -> (wave: PCMWaveFile, report: NormalizationReport) {
        let inputLufs = estimateIntegratedLufs(of: wave)
        guard !wave.samples.isEmpty, inputLufs > -70.0 else {
            let report = NormalizationReport(
                inputIntegratedLufs: inputLufs,
                outputIntegratedLufs: inputLufs,
                appliedGainDb: 0.0,
                outputPeakDbfs: -120.0
            )
            return (wave, report)
        }

        let rawGainDb = targetLufs - inputLufs
        let clampedGainDb = min(max(rawGainDb, -24.0), maxBoostDb)
        let linearGain = pow(10.0, clampedGainDb / 20.0)
        let peakCeiling = pow(10.0, truePeakLimitDbfs / 20.0)
        let fullScale = fullScaleValue(bitsPerSample: wave.bitsPerSample)
        let maxSampleInt = Int32(fullScale - 1.0)
        let minSampleInt = -Int32(fullScale)

        var output = [Int32](repeating: 0, count: wave.samples.count)
        var peakNorm = 0.0
        let windowFrames = max(1, wave.sampleRate / 10)
        let channels = max(1, wave.channels)
        let windowSampleCount = windowFrames * channels
        var windowSumSq = 0.0
        var windowCount = 0
        var outEnergySum = 0.0
        var outActiveWindows = 0

        for i in wave.samples.indices {
            let normalized = (Double(wave.samples[i]) / fullScale) * linearGain
            let limited = softLimit(normalized, ceiling: peakCeiling)
            peakNorm = max(peakNorm, abs(limited))
            let quantized = (limited * fullScale).rounded()
            let clampedInt = Int32(max(Double(minSampleInt), min(Double(maxSampleInt), quantized)))
            output[i] = clampedInt

            let outNorm = Double(clampedInt) / fullScale
            windowSumSq += outNorm * outNorm
            windowCount += 1
            if windowCount == windowSampleCount || i == wave.samples.count - 1 {
                let meanSq = windowSumSq / Double(max(1, windowCount))
                let db = meanSq > 1e-12 ? (10.0 * log10(meanSq)) : -120.0
                if db > -70.0 {
                    outEnergySum += meanSq
                    outActiveWindows += 1
                }
                windowSumSq = 0.0
                windowCount = 0
            }
        }

        let normalizedWave = PCMWaveFile(
            sampleRate: wave.sampleRate,
            channels: wave.channels,
            bitsPerSample: wave.bitsPerSample,
            samples: output
        )
        let outLufs: Double
        if outActiveWindows > 0 {
            let avgEnergy = outEnergySum / Double(outActiveWindows)
            outLufs = avgEnergy > 1e-12 ? (10.0 * log10(avgEnergy) - 0.691) : -120.0
        } else {
            outLufs = -120.0
        }
        let outPeakDb = peakNorm > 1e-6 ? (20.0 * log10(peakNorm)) : -120.0
        let report = NormalizationReport(
            inputIntegratedLufs: inputLufs,
            outputIntegratedLufs: outLufs,
            appliedGainDb: clampedGainDb,
            outputPeakDbfs: outPeakDb
        )
        return (normalizedWave, report)
    }

    /// 软膝限幅器：在 0.85 * ceiling 以下完全线性透明，超出后用双曲正切平滑压制到 ceiling 以内。
    private static func softLimit(_ sample: Double, ceiling: Double) -> Double {
        let sign = sample < 0 ? -1.0 : 1.0
        let mag = abs(sample)
        let knee = ceiling * 0.85
        guard mag > knee else { return sample }
        let headroom = max(1e-6, ceiling - knee)
        let excess = (mag - knee) / headroom
        let compressed = knee + headroom * tanh(excess)
        return sign * min(ceiling, compressed)
    }

    private static func fullScaleValue(bitsPerSample: Int) -> Double {
        bitsPerSample == 16 ? 32_768.0 : 8_388_608.0
    }
}
