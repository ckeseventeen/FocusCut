import Foundation

/// 合成音频的规格。
///
/// 生成的音频有**已知的正确答案**：哪里有声音、哪里是静音、每条轨从哪开始。
/// `measure-sync` 和 `measure-cuts` 的测量值必须与这些已知答案对上，否则就是算法或工具出了问题。
public struct SyntheticAudioSpec: Equatable, Sendable {

    /// 采样率（Hz）。spec.md §6.1 规定 `mic.wav` 是 48kHz。
    public var sampleRate: Int

    /// 位深。spec.md §6.1 规定 24-bit。
    public var bitsPerSample: Int

    /// 音频总时长（微秒）。
    public var durationUs: Int64

    /// 该轨相对主机统一时钟的起始偏移（微秒）。
    ///
    /// 生成时会在开头填充这么长的数字静音，`measure-sync` 就是靠找第一个非静音样本测出这个值。
    public var startOffsetUs: Int64

    /// 有声段的频率（Hz）。
    public var toneFrequencyHz: Double

    /// 有声段的幅度（相对满幅，0.0–1.0）。
    public var toneAmplitude: Double

    /// 静音段的幅度（相对满幅）。
    ///
    /// 不用纯 0：真实录音的静音段有底噪，而纯 0 会让峰值测量退化到对数域的负无穷。
    public var silenceAmplitude: Double

    /// 已知位置的静音段（源时间，微秒）。
    public var silences: [TimeRange]

    public init(
        sampleRate: Int = 48_000,
        bitsPerSample: Int = 24,
        durationUs: Int64,
        startOffsetUs: Int64,
        toneFrequencyHz: Double = 440,
        toneAmplitude: Double = 0.5,
        silenceAmplitude: Double = 0.001,
        silences: [TimeRange] = []
    ) {
        self.sampleRate = sampleRate
        self.bitsPerSample = bitsPerSample
        self.durationUs = durationUs
        self.startOffsetUs = startOffsetUs
        self.toneFrequencyHz = toneFrequencyHz
        self.toneAmplitude = toneAmplitude
        self.silenceAmplitude = silenceAmplitude
        self.silences = silences
    }
}

/// 合成音频生成器。
public enum SyntheticAudio {

    /// 按规格渲染一段合成音频。
    ///
    /// - 开头 `startOffsetUs` 长度是数字静音（0），用来让 `measure-sync` 测出偏移。
    /// - 落在 `silences` 里的时间点输出低幅底噪。
    /// - 其余时间输出 `toneAmplitude` 幅度的正弦波。
    ///
    /// 时间换算一律用 `Int64` 微秒和整数帧号（D2）；只有波形本身的相位计算用浮点，
    /// 那是数学运算的结果，不是被存储的时间。
    public static func render(_ spec: SyntheticAudioSpec) -> PCMWaveFile {
        let frameCount = Int(spec.durationUs * Int64(spec.sampleRate) / 1_000_000)
        let fullScale = Double(spec.bitsPerSample == 24 ? 8_388_607 : 32_767)
        var samples = [Int32](repeating: 0, count: frameCount)

        for frame in 0..<frameCount {
            let tUs = Int64(frame) * 1_000_000 / Int64(spec.sampleRate)

            // 轨道开始之前的部分是数字静音。
            guard tUs >= spec.startOffsetUs else { continue }

            let inSilence = spec.silences.contains { $0.contains(tUs) }
            let amplitude = inSilence ? spec.silenceAmplitude : spec.toneAmplitude

            let seconds = Double(tUs) / 1_000_000.0
            let value = amplitude * sin(2.0 * .pi * spec.toneFrequencyHz * seconds) * fullScale
            samples[frame] = Int32(value.rounded())
        }

        return PCMWaveFile(
            sampleRate: spec.sampleRate,
            channels: 1,
            bitsPerSample: spec.bitsPerSample,
            samples: samples
        )
    }
}
