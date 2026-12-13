import Foundation

/// 切点交叉淡化音频拼接器（D7：切点两侧强制交叉淡化，消除爆音）。
public enum AudioCrossfadeRenderer {

    public struct Source: Sendable {
        public let wave: PCMWaveFile
        public let startOffsetUs: Int64

        public init(wave: PCMWaveFile, startOffsetUs: Int64 = 0) {
            self.wave = wave
            self.startOffsetUs = startOffsetUs
        }
    }

    /// 把 `Timeline` 中的 `.keep` 段按源时间拼接；多条音轨在同一源时间位置混音。
    /// 输出时长始终与保留时间线一致，轨道未开始或提前结束的部分写静音。
    public static func render(
        timeline: Timeline,
        wave: PCMWaveFile,
        startOffsetUs: Int64 = 0
    ) -> PCMWaveFile {
        render(timeline: timeline, sources: [Source(wave: wave, startOffsetUs: startOffsetUs)])
    }

    public static func render(timeline: Timeline, sources: [Source]) -> PCMWaveFile {
        let orderedSegments = timeline.segments.filter(\.range.isOrdered)
        let keepSegments = orderedSegments.filter { $0.status == .keep }
        let validSources = sources.filter {
            $0.wave.sampleRate > 0 && $0.wave.channels > 0 && $0.wave.frameCount > 0
        }
        let outputRate = validSources.first?.wave.sampleRate ?? AppConstants.defaultAudioSampleRate
        let outputChannels = validSources.contains { $0.wave.channels > 1 } ? 2 : 1
        guard !keepSegments.isEmpty else {
            return PCMWaveFile(sampleRate: outputRate, channels: outputChannels, bitsPerSample: 24, samples: [])
        }

        let hasLeadingCut = orderedSegments.first?.status == .cut
        let hasTrailingCut = orderedSegments.last?.status == .cut
        let sourceGain = 1.0 / Double(validSources.count)
        let totalFrames = keepSegments.reduce(0) { partial, segment in
            partial + max(0, frameIndex(segment.sourceEndUs, sampleRate: outputRate)
                - frameIndex(segment.sourceStartUs, sampleRate: outputRate))
        }
        var output = [Int32](repeating: 0, count: totalFrames * outputChannels)
        var outputFrame = 0

        for (segmentIndex, segment) in keepSegments.enumerated() {
            let startFrame = frameIndex(segment.sourceStartUs, sampleRate: outputRate)
            let endFrame = frameIndex(segment.sourceEndUs, sampleRate: outputRate)
            let frameCount = max(0, endFrame - startFrame)
            guard frameCount > 0 else { continue }

            let needsFadeIn = (segmentIndex == 0 && hasLeadingCut)
                || (segmentIndex > 0 && keepSegments[segmentIndex - 1].sourceEndUs != segment.sourceStartUs)
            let needsFadeOut = (segmentIndex == keepSegments.count - 1 && hasTrailingCut)
                || (segmentIndex < keepSegments.count - 1
                    && keepSegments[segmentIndex + 1].sourceStartUs != segment.sourceEndUs)
            let fadeUs = max(0, segment.audioFadeUs ?? AppConstants.audioCrossfadeUs)
            let desiredFadeFrames = frameIndex(fadeUs, sampleRate: outputRate)
            let fadeInFrames = needsFadeIn ? min(desiredFadeFrames, frameCount / 2) : 0
            let fadeOutFrames = needsFadeOut ? min(desiredFadeFrames, frameCount / 2) : 0

            for localFrame in 0..<frameCount {
                let sourceUs = segment.sourceStartUs
                    + Int64(localFrame) * 1_000_000 / Int64(outputRate)
                var gain = 1.0
                if fadeInFrames > 0 && localFrame < fadeInFrames {
                    gain *= Double(localFrame) / Double(fadeInFrames)
                }
                if fadeOutFrames > 0 && localFrame >= frameCount - fadeOutFrames {
                    gain *= Double(frameCount - 1 - localFrame) / Double(fadeOutFrames)
                }

                for channel in 0..<outputChannels {
                    var mixed = 0.0
                    for source in validSources {
                        let relativeUs = sourceUs - source.startOffsetUs
                        guard relativeUs >= 0 else { continue }
                        let sourceFrame = frameIndex(relativeUs, sampleRate: source.wave.sampleRate)
                        guard sourceFrame < source.wave.frameCount else { continue }
                        let sourceChannel = source.wave.channels == 1 ? 0 : min(channel, source.wave.channels - 1)
                        let sampleIndex = sourceFrame * source.wave.channels + sourceChannel
                        guard sampleIndex < source.wave.samples.count else { continue }

                        let sample = source.wave.samples[sampleIndex]
                        let scaled = source.wave.bitsPerSample == 16 ? Int64(sample) * 256 : Int64(sample)
                        mixed += Double(scaled) * gain * sourceGain
                    }
                    let destination = (outputFrame + localFrame) * outputChannels + channel
                    output[destination] = Int32(max(-8_388_608, min(8_388_607, mixed.rounded())))
                }
            }
            outputFrame += frameCount
        }

        return PCMWaveFile(sampleRate: outputRate, channels: outputChannels, bitsPerSample: 24, samples: output)
    }

    private static func frameIndex(_ timeUs: Int64, sampleRate: Int) -> Int {
        guard timeUs > 0, sampleRate > 0 else { return 0 }
        return Int(timeUs * Int64(sampleRate) / 1_000_000)
    }
}
