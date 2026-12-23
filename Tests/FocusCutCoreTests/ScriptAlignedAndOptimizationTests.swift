import Foundation
import Testing
@testable import FocusCutCore

@Suite("Script-Aligned Rough Cut, Smart Framing & Loudness Tests")
struct ScriptAlignedAndOptimizationTests {

    @Test("脚本对齐粗剪：自动删去 NG 重录、修正技术术语拼写，且严格保护自由发挥区间")
    func scriptAlignedRoughCutAndOffScriptProtection() throws {
        let script = ScriptDocument.parse(markdown: """
        # 演示
        今天演示 ScreenCaptureKit 录屏。
        """)

        // 构造：前 3 词卡壳重录 + 第 4~7 词完整终稿（含拼写错误）+ 第 8~13 词落在自由发挥保护区间（即使重复也不误删）
        let words: [Word] = [
            Word(text: "今天", startUs: 200_000, endUs: 450_000, confidence: 0.95),
            Word(text: "演示", startUs: 460_000, endUs: 700_000, confidence: 0.95),
            Word(text: "呃", startUs: 750_000, endUs: 900_000, confidence: 0.80),
            Word(text: "今天", startUs: 1_300_000, endUs: 1_550_000, confidence: 0.98),
            Word(text: "演示", startUs: 1_560_000, endUs: 1_800_000, confidence: 0.98),
            Word(text: "ScreenCaptureHit", startUs: 1_850_000, endUs: 2_400_000, confidence: 0.82),
            Word(text: "录屏", startUs: 2_450_000, endUs: 2_800_000, confidence: 0.98),
            // 自由发挥区间（4s~8s）内故意重复两次「顺便」「说下」，应被保护不删除
            Word(text: "顺便", startUs: 4_100_000, endUs: 4_350_000, confidence: 0.95),
            Word(text: "说下", startUs: 4_400_000, endUs: 4_650_000, confidence: 0.95),
            Word(text: "顺便", startUs: 5_000_000, endUs: 5_250_000, confidence: 0.95),
            Word(text: "说下", startUs: 5_300_000, endUs: 5_550_000, confidence: 0.95)
        ]
        let silences: [Silence] = [
            Silence(startUs: 950_000, endUs: 1_250_000),
            Silence(startUs: 2_900_000, endUs: 4_000_000)
        ]
        let transcript = Transcript(language: "zh", model: "test", words: words, silences: silences)
        let telemetry = PrompterTelemetry(
            offScriptIntervals: [OffScriptInterval(startUs: 4_000_000, endUs: 8_000_000)]
        )

        let suggestion = ScriptAlignedRoughCut.analyze(
            transcript: transcript,
            script: script,
            telemetry: telemetry
        )

        let cutActions = suggestion.actions.filter {
            if case .cutWordRange = $0 { return true }
            return false
        }
        let replaceActions = suggestion.actions.filter {
            if case .replaceText = $0 { return true }
            return false
        }

        // 只删除了开头的 NG 重录（0...2），保护了自由发挥区间的重复短语。
        #expect(cutActions.count == 1)
        #expect(cutActions.contains(.cutWordRange(startIndex: 0, endIndex: 2, reason: "脚本对齐：NG 重录前奏")))
        #expect(replaceActions.contains(.replaceText(wordIndex: 5, corrected: "ScreenCaptureKit")))

        // 验证结果接入 RoughCutApplier 后能产出合法 EDL。
        let baseTimeline = Timeline(segments: [
            Segment(id: "seg_0001", sourceStartUs: 0, sourceEndUs: 8_000_000, status: .keep)
        ], zooms: [])
        let applied = try RoughCutApplier.apply(
            suggestion,
            to: transcript,
            baseTimeline: baseTimeline,
            sourceDurationUs: 8_000_000
        )
        #expect(applied.transcript.words[5].text == "ScreenCaptureKit")
        #expect(EDLValidator.validate(timeline: applied.timeline, sourceDurationUs: 8_000_000).isValid)
    }

    @Test("中文滑窗 NG 检测：切词边界不同且无空格时仍可准确识别重录前奏")
    func chineseSlidingWindowRetakeDetection() throws {
        let script = ScriptDocument.parse(markdown: """
        # 开场
        今天我们演示录屏自动缩放效果。
        """)
        // 第一遍说卡壳了，且 ASR 切词为「今天」「我们演」「示」；第二遍完整重说时切词为「今天我们」「演示」「录屏」「自动缩放」「效果」
        let words: [Word] = [
            Word(text: "今天", startUs: 100_000, endUs: 320_000, confidence: 0.94),
            Word(text: "我们演", startUs: 330_000, endUs: 600_000, confidence: 0.90),
            Word(text: "呃", startUs: 650_000, endUs: 820_000, confidence: 0.78),
            Word(text: "今天我们", startUs: 1_200_000, endUs: 1_650_000, confidence: 0.98),
            Word(text: "演示", startUs: 1_660_000, endUs: 1_950_000, confidence: 0.98),
            Word(text: "录屏", startUs: 1_960_000, endUs: 2_300_000, confidence: 0.98),
            Word(text: "自动缩放", startUs: 2_310_000, endUs: 2_900_000, confidence: 0.98),
            Word(text: "效果", startUs: 2_910_000, endUs: 3_250_000, confidence: 0.98)
        ]
        let transcript = Transcript(language: "zh", model: "test", words: words, silences: [])
        let suggestion = ScriptAlignedRoughCut.analyze(
            transcript: transcript,
            script: script,
            telemetry: nil
        )
        #expect(suggestion.actions.contains(.cutWordRange(startIndex: 0, endIndex: 2, reason: "脚本对齐：NG 重录前奏")))
    }

    @Test("Smart Framing：缩放目标落入右下角人像画中画区域时自动推离遮挡区")
    func smartFramingAvoidsPortraitCorner() {
        let events = [
            MouseEvent(tUs: 2_000_000, type: .leftDown, x: 0.88, y: 0.85)
        ]
        let avoidance = ZoomClusterer.PortraitAvoidance(
            corner: "bottom_right",
            portraitScale: 0.28,
            portraitShape: "circle"
        )
        let zooms = ZoomClusterer.generateZooms(
            from: events,
            sourceDurationUs: 6_000_000,
            keepRanges: [TimeRange(startUs: 0, endUs: 6_000_000)],
            portraitAvoidance: avoidance
        )
        #expect(zooms.count == 1)
        // 原始点击在 (0.88, 0.85)，避让后应向左上移出右下人像遮挡区且保持在合法坐标范围 [0, 1]。
        let pt = zooms[0].targetPoint
        #expect(pt.x < 0.88 || pt.y < 0.85)
        #expect(pt.x >= 0.0 && pt.x <= 1.0 && pt.y >= 0.0 && pt.y <= 1.0)
    }

    @Test("AudioLoudnessNormalizer：将偏小音量提升至接近 -14 LUFS 且峰值不超过 -1 dBFS")
    func loudnessNormalizationConvergesAndLimitsPeak() {
        let sampleRate = 48_000
        let totalFrames = sampleRate // 1 秒正弦波
        let lowAmp = 0.04 // 约 -28 dBFS 偏轻人声
        var samples = [Int32](repeating: 0, count: totalFrames)
        for i in 0..<totalFrames {
            let phase = 2.0 * Double.pi * 440.0 * Double(i) / Double(sampleRate)
            samples[i] = Int32((sin(phase) * lowAmp * 8_388_607.0).rounded())
        }
        let quietWave = PCMWaveFile(sampleRate: sampleRate, channels: 1, bitsPerSample: 24, samples: samples)

        let (normalized, report) = AudioLoudnessNormalizer.normalize(quietWave)
        #expect(report.appliedGainDb > 8.0)
        #expect(abs(report.outputIntegratedLufs - AppConstants.audioTargetLufs) < 1.5)
        #expect(report.outputPeakDbfs <= AppConstants.audioTruePeakLimitDbfs + 0.05)
        #expect(normalized.frameCount == quietWave.frameCount)
    }
}
