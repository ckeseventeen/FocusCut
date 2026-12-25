import Foundation

/// 人声驱动的背景音 / BGM 自动闪避器（纯 DSP，零外部依赖）。
///
/// 通过主旁白轨 20ms RMS 能量包络检测有声区间，对副音轨（系统音 / 配乐）施加平滑 attack/release 衰减，
/// 保证人声说话时背景音自动压低，停顿时自然回升，不突兀不爆音。
public enum AudioDuckingMixer {

    public struct Config: Equatable, Sendable {
        /// 判定人声激活的 RMS 阈值（dBFS）。
        public var speechThresholdDbfs: Double
        /// 人声说话时副轨衰减量（负分贝，例如 -12 dB ≈ 0.25× 振幅）。
        public var duckDepthDb: Double
        /// 压低响应时间（微秒，默认 80ms）。
        public var attackUs: Int64
        /// 回升释放时间（微秒，默认 280ms）。
        public var releaseUs: Int64
        /// 人声结束后继续保持压低的保持时间（微秒，默认 160ms，防止字间抽吸感）。
        public var holdUs: Int64

        public init(
            speechThresholdDbfs: Double = -34.0,
            duckDepthDb: Double = -12.0,
            attackUs: Int64 = 80_000,
            releaseUs: Int64 = 280_000,
            holdUs: Int64 = 160_000
        ) {
            self.speechThresholdDbfs = speechThresholdDbfs
            self.duckDepthDb = duckDepthDb
            self.attackUs = attackUs
            self.releaseUs = releaseUs
            self.holdUs = holdUs
        }
    }

    /// 按主旁白轨的语音包络对背景音轨执行自动闪避，返回处理后的同规格 `PCMWaveFile`。
    public static func duck(
        background: PCMWaveFile,
        againstSpeech speech: PCMWaveFile,
        config: Config = Config()
    ) -> PCMWaveFile {
        guard background.frameCount > 0, speech.frameCount > 0 else { return background }

        let bgRate = max(1, background.sampleRate)
        let speechRate = max(1, speech.sampleRate)
        let bgChannels = max(1, background.channels)
        let spChannels = max(1, speech.channels)

        // 20ms 分块计算人声活跃掩码
        let hopFrames = max(1, (bgRate * 20) / 1_000)
        let blockCount = (background.frameCount + hopFrames - 1) / hopFrames
        let thresholdLinear = pow(10.0, config.speechThresholdDbfs / 20.0)
        let duckGain = min(1.0, max(0.05, pow(10.0, config.duckDepthDb / 20.0)))
        let maxAbs = 8_388_608.0

        var speechActive = [Bool](repeating: false, count: blockCount)
        for b in 0..<blockCount {
            let bgStart = b * hopFrames
            let bgEnd = min(background.frameCount, bgStart + hopFrames)
            let spStart = Int((Int64(bgStart) * Int64(speechRate)) / Int64(bgRate))
            let spEnd = min(speech.frameCount, Int((Int64(bgEnd) * Int64(speechRate)) / Int64(bgRate)))
            guard spEnd > spStart else { continue }

            var sumSq = 0.0
            let count = spEnd - spStart
            for f in spStart..<spEnd {
                var mono = 0.0
                for c in 0..<spChannels {
                    mono += Double(speech.samples[f * spChannels + c]) / maxAbs
                }
                mono /= Double(spChannels)
                sumSq += mono * mono
            }
            let rms = sqrt(sumSq / Double(max(1, count)))
            if rms >= thresholdLinear {
                speechActive[b] = true
            }
        }

        // Hold 延展：避免字间短停顿引起抽吸感
        let holdBlocks = max(0, Int((config.holdUs + 19_999) / 20_000))
        var heldActive = speechActive
        var remainHold = 0
        for b in 0..<blockCount {
            if speechActive[b] {
                heldActive[b] = true
                remainHold = holdBlocks
            } else if remainHold > 0 {
                heldActive[b] = true
                remainHold -= 1
            }
        }

        // 逐帧平滑 attack / release 增益曲线
        let attackCoeff = exp(-1.0 / max(1.0, Double(bgRate) * Double(config.attackUs) / 1_000_000.0))
        let releaseCoeff = exp(-1.0 / max(1.0, Double(bgRate) * Double(config.releaseUs) / 1_000_000.0))

        var outSamples = background.samples
        var currentGain = 1.0
        for f in 0..<background.frameCount {
            let blockIdx = min(blockCount - 1, f / hopFrames)
            let target = heldActive[blockIdx] ? duckGain : 1.0
            let coeff = target < currentGain ? attackCoeff : releaseCoeff
            currentGain = coeff * currentGain + (1.0 - coeff) * target

            for c in 0..<bgChannels {
                let idx = f * bgChannels + c
                let scaled = (Double(outSamples[idx]) * currentGain).rounded()
                outSamples[idx] = Int32(max(-8_388_608.0, min(8_388_607.0, scaled)))
            }
        }

        return PCMWaveFile(
            sampleRate: background.sampleRate,
            channels: background.channels,
            bitsPerSample: background.bitsPerSample,
            samples: outSamples
        )
    }
}
