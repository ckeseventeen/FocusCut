import Foundation
import Testing
@testable import FocusCutCore

@Suite("AudioAndWaveformTests")
struct AudioAndWaveformTests {

    private func makeSimpleTimeline(durationUs: Int64 = 1_000_000) -> Timeline {
        Timeline(
            segments: [
                Segment(id: "seg_1", sourceStartUs: 0, sourceEndUs: durationUs, status: .keep, layout: .macWithPip)
            ],
            zooms: []
        )
    }

    @Test("多轨混音遇到全静音伴轨时不会衰减主麦克风人声峰值")
    func silentCompanionTrackDoesNotAttenuateMicVoice() {
        let rate = 48_000
        let sampleCount = rate // 1s
        let micSamples = (0..<sampleCount).map { idx -> Int32 in
            Int32(4_000_000.0 * sin(Double(idx) * 2.0 * .pi * 440.0 / Double(rate)))
        }
        let silentSamples = [Int32](repeating: 0, count: sampleCount)

        let mic = PCMWaveFile(sampleRate: rate, channels: 1, bitsPerSample: 24, samples: micSamples)
        let silentSys = PCMWaveFile(sampleRate: rate, channels: 1, bitsPerSample: 24, samples: silentSamples)
        let timeline = makeSimpleTimeline(durationUs: 1_000_000)

        let rendered = AudioCrossfadeRenderer.render(
            timeline: timeline,
            sources: [
                AudioCrossfadeRenderer.Source(wave: mic, gain: 1.0),
                AudioCrossfadeRenderer.Source(wave: silentSys, gain: 1.0)
            ]
        )

        let inputPeak = Double(mic.peak(inFrames: 0..<mic.frameCount))
        let outputPeak = Double(rendered.peak(inFrames: 0..<rendered.frameCount))
        #expect(inputPeak > 3_900_000)
        #expect(outputPeak / inputPeak >= 0.98)
    }

    @Test("多轨混音尊重零增益静音并在双活跃轨超限时安全归一化")
    func multiTrackMixHonorsZeroGainAndNormalizesActiveSources() {
        let rate = 48_000
        let sampleCount = rate / 2 // 0.5s
        let loudSamples = [Int32](repeating: 6_000_000, count: sampleCount)
        let sysSamples = [Int32](repeating: 4_000_000, count: sampleCount)

        let mic = PCMWaveFile(sampleRate: rate, channels: 1, bitsPerSample: 24, samples: loudSamples)
        let sys = PCMWaveFile(sampleRate: rate, channels: 1, bitsPerSample: 24, samples: sysSamples)
        let timeline = makeSimpleTimeline(durationUs: 500_000)

        // 静音副轨（gain == 0）不应拉低主轨
        let micOnly = AudioCrossfadeRenderer.render(
            timeline: timeline,
            sources: [
                AudioCrossfadeRenderer.Source(wave: mic, gain: 1.0),
                AudioCrossfadeRenderer.Source(wave: sys, gain: 0.0)
            ]
        )
        #expect(micOnly.peak(inFrames: 0..<micOnly.frameCount) >= 5_900_000)

        // 两路活跃轨合并时，归一化确保不削波且保持平衡输出
        let mixedBoth = AudioCrossfadeRenderer.render(
            timeline: timeline,
            sources: [
                AudioCrossfadeRenderer.Source(wave: mic, gain: 1.0),
                AudioCrossfadeRenderer.Source(wave: sys, gain: 1.0)
            ]
        )
        let peakBoth = mixedBoth.peak(inFrames: 0..<mixedBoth.frameCount)
        #expect(peakBoth > 4_800_000)
        #expect(peakBoth <= 8_388_607)
    }

    @Test("RMSEnvelope.waveformBins 输出精确桶数并区分有声段与静音段")
    func waveformBinsDistinguishLoudAndSilentRegions() {
        let rate = 48_000
        var samples = [Int32](repeating: 0, count: rate) // 1s
        for idx in 0..<(rate / 2) {
            samples[idx] = Int32(3_500_000.0 * sin(Double(idx) * 0.1))
        }
        let wave = PCMWaveFile(sampleRate: rate, channels: 1, bitsPerSample: 24, samples: samples)
        let bins = RMSEnvelope.waveformBins(wave: wave, binCount: 40)

        #expect(bins.count == 40)
        #expect(bins.allSatisfy { $0 >= 0 && $0 <= 1 })
        let firstHalfAvg = bins.prefix(18).reduce(Float(0), +) / 18
        let secondHalfAvg = bins.suffix(18).reduce(Float(0), +) / 18
        #expect(firstHalfAvg > 0.25)
        #expect(secondHalfAvg < 0.05)
    }

    @Test("Style 支持新版人像位置/比例/形状/镜像与双轨混音字段往返且兼容旧 JSON")
    func styleExtendedFieldsRoundTripAndDecodeLegacyDefaults() throws {
        let custom = Style(
            wallpaper: "gradient_warm",
            paddingPx: 48,
            cornerRadiusPx: 16,
            portraitMode: "blur",
            iosBezelEnabled: false,
            cursorEnabled: false,
            clickEffectEnabled: true,
            keystrokeOverlayEnabled: true,
            portraitCorner: "center_left",
            portraitScale: 0.45,
            portraitShape: "rounded_rect",
            portraitMirrored: true,
            micVolume: 1.25,
            systemAudioVolume: 0.45,
            micMuted: false,
            systemAudioMuted: true
        )
        let data = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(Style.self, from: data)
        #expect(decoded == custom)

        let legacyEightFieldJSON = """
        {
          "wallpaper": "solid_slate",
          "paddingPx": 32,
          "cornerRadiusPx": 12,
          "portraitMode": "off",
          "iosBezelEnabled": true,
          "cursorEnabled": true,
          "clickEffectEnabled": false,
          "keystrokeOverlayEnabled": true
        }
        """.data(using: .utf8)!
        let legacyDecoded = try JSONDecoder().decode(Style.self, from: legacyEightFieldJSON)
        #expect(legacyDecoded.portraitCorner == "bottom_right")
        #expect(legacyDecoded.portraitScale == AppConstants.portraitDefaultScale)
        #expect(legacyDecoded.portraitShape == "circle")
        #expect(legacyDecoded.portraitMirrored == false)
        #expect(legacyDecoded.micVolume == 1.0)
        #expect(legacyDecoded.systemAudioVolume == 1.0)
        #expect(legacyDecoded.micMuted == false)
        #expect(legacyDecoded.systemAudioMuted == false)
    }
}
