import Foundation
import Testing
@testable import FocusCutCore

@Suite("PerformanceOptimizationCoreTests")
struct PerformanceOptimizationCoreTests {

    @Test("PCMWaveFile: 零拷贝解码与单分配编码往返一致（16/24-bit、单/双声道、空样本）及 hasSignal 边界")
    func pcmWaveRoundTripAndHasSignal() throws {
        let cases: [PCMWaveFile] = [
            PCMWaveFile(sampleRate: 48_000, channels: 1, bitsPerSample: 24, samples: [-8_388_608, -123_456, 0, 456_789, 8_388_607]),
            PCMWaveFile(sampleRate: 44_100, channels: 2, bitsPerSample: 24, samples: [-1_000_000, 2_000_000, 3_000_000, -4_000_000]),
            PCMWaveFile(sampleRate: 16_000, channels: 1, bitsPerSample: 16, samples: [-32_768, -100, 0, 100, 32_767]),
            PCMWaveFile(sampleRate: 48_000, channels: 2, bitsPerSample: 16, samples: []),
        ]
        for original in cases {
            let encoded = original.encoded()
            #expect(encoded.count == 44 + original.samples.count * (original.bitsPerSample / 8))
            let decoded = try PCMWaveFile(data: encoded)
            #expect(decoded == original)
        }

        let silent = PCMWaveFile(sampleRate: 48_000, channels: 1, bitsPerSample: 24, samples: [0, 16, -16, 5])
        #expect(!silent.hasSignal(above: 16))
        #expect(silent.hasSignal(above: 15))

        let withMin = PCMWaveFile(sampleRate: 48_000, channels: 1, bitsPerSample: 24, samples: [0, Int32.min])
        #expect(withMin.hasSignal(above: 1_000_000))
    }

    @Test("RMSEnvelope.compute: 单遍分块快路径与 frameDbfs 在默认/非整除窗口/双声道/尾帧上精确一致")
    func rmsEnvelopeMatchesFrameDbfs() {
        let rate = 48_000
        let totalFrames = 5_111 // 故意非整除，覆盖尾帧
        var stereo = [Int32]()
        stereo.reserveCapacity(totalFrames * 2)
        for f in 0..<totalFrames {
            let amp = (f < 2_000) ? 0.0 : 4_000_000.0
            let l = Int32(amp * sin(Double(f) * 0.08))
            let r = Int32(amp * 0.5 * cos(Double(f) * 0.05))
            stereo.append(l)
            stereo.append(r)
        }
        let wave = PCMWaveFile(sampleRate: rate, channels: 2, bitsPerSample: 24, samples: stereo)
        let fullScale = Double(wave.fullScale)

        // 1) 默认 10ms window / 5ms hop（走单遍分块快路径）
        let fastFrames = RMSEnvelope.compute(wave: wave)
        #expect(!fastFrames.isEmpty)
        let wFrames = max(1, wave.frameIndex(forUs: AppConstants.silenceFrameWindowUs))
        let hFrames = max(1, wave.frameIndex(forUs: AppConstants.silenceFrameHopUs))
        var startFrame = 0
        for frame in fastFrames {
            let endFrame = min(totalFrames, startFrame + wFrames)
            let expectedDb = RMSEnvelope.frameDbfs(wave: wave, frameRange: startFrame..<endFrame, fullScale: fullScale)
            #expect(frame.startUs == wave.us(forFrameIndex: startFrame))
            #expect(frame.endUs == wave.us(forFrameIndex: endFrame))
            #expect(abs(frame.dbfs - expectedDb) < 1e-9)
            startFrame += hFrames
        }

        // 2) 非整除窗口 15ms / 4ms（走回退路径）
        let fallbackFrames = RMSEnvelope.compute(wave: wave, windowUs: 15_000, hopUs: 4_000)
        #expect(!fallbackFrames.isEmpty)
        #expect(fallbackFrames.last?.endUs == wave.us(forFrameIndex: totalFrames))
    }

    @Test("AudioCrossfadeRenderer: 同采样率快路径与混采样率分支一致，正确处理淡化/偏移/静音伴轨")
    func audioCrossfadeParityAndEdgeCases() {
        let rate = 48_000
        let count = rate // 1s
        let monoSamples = (0..<count).map { idx in
            Int32(3_000_000.0 * sin(Double(idx) * 2.0 * .pi * 440.0 / Double(rate)))
        }
        let mic = PCMWaveFile(sampleRate: rate, channels: 1, bitsPerSample: 24, samples: monoSamples)
        let silentBg = PCMWaveFile(sampleRate: rate, channels: 2, bitsPerSample: 24, samples: [Int32](repeating: 0, count: count * 2))
        let timeline = Timeline(segments: [
            Segment(id: "seg_1", sourceStartUs: 0, sourceEndUs: 200_000, status: .cut, reason: "去开头"),
            Segment(id: "seg_2", sourceStartUs: 200_000, sourceEndUs: 800_000, status: .keep, layout: .macWithPip, audioFadeUs: 20_000),
            Segment(id: "seg_3", sourceStartUs: 800_000, sourceEndUs: 1_000_000, status: .cut, reason: "去结尾"),
        ])

        let fastOut = AudioCrossfadeRenderer.render(
            timeline: timeline,
            sources: [
                .init(wave: mic, startOffsetUs: 100_000, gain: 0.9),
                .init(wave: silentBg, startOffsetUs: 0, gain: 0.9),
            ]
        )
        // 混合采样率（附加一条 24kHz 极微弱非静音副轨强制走通用分支，总增益 0.91 <= 1.0 避免触发归一化缩放）
        let quiet24k = PCMWaveFile(sampleRate: 24_000, channels: 1, bitsPerSample: 24, samples: [Int32](repeating: 17, count: 24_000))
        let genericOut = AudioCrossfadeRenderer.render(
            timeline: timeline,
            sources: [
                .init(wave: mic, startOffsetUs: 100_000, gain: 0.9),
                .init(wave: quiet24k, startOffsetUs: 100_000, gain: 0.01),
            ]
        )

        #expect(fastOut.frameCount == genericOut.frameCount)
        #expect(fastOut.frameCount == 28_800) // 0.6s @ 48kHz
        #expect(abs(fastOut.samples[0]) == 0) // 淡入起点为 0
        #expect(abs(fastOut.samples[fastOut.frameCount - 1]) == 0) // 淡出终点为 0
        for i in stride(from: 0, to: fastOut.frameCount, by: 37) {
            #expect(abs(fastOut.samples[i] - genericOut.samples[i]) <= 1)
        }
    }

    @Test("TimelineSegmentBuilder.nextPlayhead: 跳过短切段/连续切段/开头空白，并正确返回结尾与空保留状态")
    func nextPlayheadHandlesCutsAndBoundaries() {
        let segments = [
            Segment(id: "s1", sourceStartUs: 100_000, sourceEndUs: 500_000, status: .keep, layout: .macWithPip),
            Segment(id: "s2", sourceStartUs: 500_000, sourceEndUs: 510_000, status: .cut, reason: "短切"),
            Segment(id: "s3", sourceStartUs: 510_000, sourceEndUs: 520_000, status: .cut, reason: "连切"),
            Segment(id: "s4", sourceStartUs: 520_000, sourceEndUs: 900_000, status: .keep, layout: .macWithPip),
            Segment(id: "s5", sourceStartUs: 900_000, sourceEndUs: 1_000_000, status: .cut, reason: "尾切"),
        ]
        #expect(TimelineSegmentBuilder.nextPlayhead(from: 0, deltaUs: 33_000, in: segments, sourceDurationUs: 1_000_000) == .advance(33_000))
        #expect(TimelineSegmentBuilder.nextPlayhead(from: 490_000, deltaUs: 33_000, in: segments, sourceDurationUs: 1_000_000) == .advance(520_000))
        #expect(TimelineSegmentBuilder.nextPlayhead(from: 880_000, deltaUs: 33_000, in: segments, sourceDurationUs: 1_000_000) == .reachedEnd(restartUs: 100_000))

        let onlyCuts = [Segment(id: "c1", sourceStartUs: 0, sourceEndUs: 500_000, status: .cut)]
        #expect(TimelineSegmentBuilder.nextPlayhead(from: 0, deltaUs: 33_000, in: onlyCuts, sourceDurationUs: 500_000) == .noKeepSegments)
    }

    @Test("SpringInterpolator: 缓存临界阻尼端点值保持 0/1 精确边界与单调递增")
    func springInterpolatorEndpointsAndMonotonicity() {
        #expect(SpringInterpolator.evaluate(progress: -0.2) == 0.0)
        #expect(SpringInterpolator.evaluate(progress: 0.0) == 0.0)
        #expect(SpringInterpolator.evaluate(progress: 1.0) == 1.0)
        #expect(SpringInterpolator.evaluate(progress: 1.5) == 1.0)

        var prev = 0.0
        for step in 1...50 {
            let p = Double(step) / 50.0
            let val = SpringInterpolator.evaluate(progress: p)
            #expect(val >= prev)
            #expect(val <= 1.000001)
            prev = val
        }
        let underdamped = SpringInterpolator.evaluate(progress: 0.4, dampingRatio: 0.7, naturalFrequency: 12.0)
        #expect(underdamped > 0 && underdamped.isFinite)
    }
}
