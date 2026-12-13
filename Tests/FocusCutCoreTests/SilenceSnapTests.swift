import Foundation
import Testing
@testable import FocusCutCore

/// 静音提取、刀位吸附、一键去静音与交叉淡化测试（T-03 标准 1-3, 7）。
@Suite("SilenceSnapTests")
struct SilenceSnapTests {

    @Test("T-03.1: RMS 包络精确检出 ≥140ms 的全部静音段，起止误差 ≤ 5ms")
    func detectSilencesWithin5ms() {
        let silences = [
            TimeRange(startUs: 1_000_000, endUs: 1_450_000),   // 450ms
            TimeRange(startUs: 2_500_000, endUs: 2_660_000),   // 160ms（大于 140ms）
            TimeRange(startUs: 3_500_000, endUs: 3_580_000)    // 80ms（短于 140ms，应忽略）
        ]
        let spec = SyntheticAudioSpec(durationUs: 4_500_000, startOffsetUs: 0, silences: silences)
        let wave = SyntheticAudio.render(spec)

        let detected = SilenceDetector.detect(in: wave)
        #expect(detected.count == 2)
        if detected.count == 2 {
            #expect(abs(detected[0].startUs - 1_000_000) <= 5_000)
            #expect(abs(detected[0].endUs - 1_450_000) <= 5_000)
            #expect(abs(detected[1].startUs - 2_500_000) <= 5_000)
            #expect(abs(detected[1].endUs - 2_660_000) <= 5_000)
        }
    }

    @Test("长音频里静音占比较小（如 5.5%）时也能完整检出，不被高底噪保护误杀")
    func sparseSilenceInLongAudioIsDetected() {
        let wave = SyntheticAudio.render(SyntheticAudioSpec(
            durationUs: SampleSpec.sourceDurationUs,
            startOffsetUs: 0,
            silences: SampleSpec.silences
        ))
        let detected = SilenceDetector.detect(in: wave)
        #expect(detected.count == SampleSpec.silences.count)
    }

    @Test("T-03.2: 候选切点返回最近静音段中点；20ms 内无静音时返回不可吸附")
    func snapToMidpointOrReportUnsnappable() {
        let silences = [
            Silence(startUs: 3_000_000, endUs: 3_500_000),
            Silence(startUs: 8_000_000, endUs: 8_600_000)
        ]

        // 落在静音段内 → 吸附到中点 3_250_000
        let inSilence = CutSnapper.snap(candidateUs: 3_015_000, silences: silences)
        #expect(inSilence == .snapped(cutUs: 3_250_000, silence: silences[0]))

        // 紧邻静音边界 15ms（≤ 20ms 搜索半径）→ 成功吸附
        let nearEdge = CutSnapper.snap(candidateUs: 2_985_000, silences: silences)
        #expect(nearEdge == .snapped(cutUs: 3_250_000, silence: silences[0]))

        // 距离静音段超过 20ms → 返回不可吸附，不静默返回原值
        let farAway = CutSnapper.snap(candidateUs: 2_900_000, silences: silences)
        #expect(farAway == .unsnappable(reason: .noSilenceInWindow))
    }

    @Test("T-03.3: 保留词紧贴或稍微伸入静音段时，刀位绝不吃进保留词")
    func snapRespectsProtectedWordBoundaries() {
        let silence = Silence(startUs: 3_000_000, endUs: 3_500_000)
        // 右侧保留词的 ASR 时间戳向左偏入到 3_200_000（覆盖了原中点 3_250_000）
        let leftWord = Word(text: "你好", startUs: 2_500_000, endUs: 3_020_000, confidence: 0.95)
        let rightWord = Word(text: "世界", startUs: 3_200_000, endUs: 3_800_000, confidence: 0.94)

        let outcome = CutSnapper.snap(
            candidateUs: 3_050_000,
            silences: [silence],
            protectedWords: [leftWord, rightWord]
        )

        guard case .snapped(let cutUs, _) = outcome else {
            Issue.record("预期在安全区间内吸附成功，实际：\(outcome)")
            return
        }
        #expect(!leftWord.range.contains(cutUs))
        #expect(!rightWord.range.contains(cutUs))
        #expect(cutUs >= leftWord.endUs && cutUs < rightWord.startUs)

        // 若保留词把整个静音段完全封锁，应拒绝吸附
        let blockingWord = Word(text: "连读", startUs: 2_950_000, endUs: 3_600_000, confidence: 0.92)
        let blocked = CutSnapper.snap(
            candidateUs: 3_250_000,
            silences: [silence],
            protectedWords: [blockingWord]
        )
        #expect(blocked == .unsnappable(reason: .blockedByProtectedWord))
    }

    @Test("T-03.7: 高底噪且无明显静音段的样本，检测为空且吸附报告不可吸附")
    func highNoiseFloorReportsUnsnappable() {
        // 底噪高达 0.2（-14 dBFS），没有任何低电平静音段
        let spec = SyntheticAudioSpec(
            durationUs: 2_000_000,
            startOffsetUs: 0,
            toneAmplitude: 0.35,
            silenceAmplitude: 0.25,
            silences: [TimeRange(startUs: 600_000, endUs: 1_200_000)]
        )
        let wave = SyntheticAudio.render(spec)
        let detected = SilenceDetector.detect(in: wave)
        #expect(detected.isEmpty)

        let outcome = CutSnapper.snap(candidateUs: 900_000, silences: detected)
        #expect(outcome == .unsnappable(reason: .noSilenceDetected))
    }

    @Test("一键去静音：生成通过 EDLValidator 且带交叉淡化的 Timeline，拼接切点跳变 ≤ 3 dB")
    func autoSilenceCutterAndCrossfade() {
        let silences = [
            TimeRange(startUs: 1_000_000, endUs: 2_200_000),  // 1.2s ≥ 900ms，应剪中间
            TimeRange(startUs: 3_000_000, endUs: 3_400_000)   // 400ms < 900ms，应保留
        ]
        let spec = SyntheticAudioSpec(durationUs: 4_500_000, startOffsetUs: 0, silences: silences)
        let wave = SyntheticAudio.render(spec)

        let detected = SilenceDetector.detect(in: wave)
        let timeline = AutoSilenceCutter.buildTimeline(
            sourceDurationUs: wave.durationUs,
            silences: detected
        )

        let validation = EDLValidator.validate(timeline: timeline, sourceDurationUs: wave.durationUs)
        #expect(validation.isValid, "一键去静音产物未通过 EDLValidator：\(validation.errors)")
        #expect(timeline.segments.contains { $0.status == .cut })

        let spliceReport = AudioMeasurement.measureSplices(timeline: timeline, wave: wave)
        #expect(!spliceReport.hasFailure)

        let processed = AudioCrossfadeRenderer.render(timeline: timeline, wave: wave)
        #expect(processed.frameCount > 0)
        #expect(processed.durationUs < wave.durationUs)
    }
}
