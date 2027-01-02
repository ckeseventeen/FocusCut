import Foundation
import Testing
@testable import FocusCutCore

/// 第二轮审查修复回归测试（P1–P3 纯逻辑与边界条件）。
@Suite("ReviewFixRound2Tests")
struct ReviewFixRound2Tests {

    private func makeTempPackage(prefix: String) throws -> ProjectPackage {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString).focuscut")
        _ = try SampleGenerator.generate(at: root)
        return ProjectPackage(root: root)
    }

    @Test("SubtitleGenerator: 嵌套重叠词生成单调不重叠 source 区间且 activeCue 准确命中")
    func subtitleNestedOverlappingWordsRemainMonotonic() {
        let transcript = Transcript(
            language: "zh",
            model: "test",
            words: [
                Word(text: "甲句", startUs: 0, endUs: 1_000_000, confidence: 0.95),
                Word(text: "乙。", startUs: 400_000, endUs: 500_000, confidence: 0.95)
            ]
        )
        let timeline = Timeline(segments: [
            Segment(id: "s1", sourceStartUs: 0, sourceEndUs: 2_000_000, status: .keep, layout: .macWithPip)
        ])

        let (cues, _) = SubtitleGenerator.generate(transcript: transcript, timeline: timeline)
        #expect(cues.count == 2)
        for idx in 1..<cues.count {
            #expect(cues[idx].sourceStartUs >= cues[idx - 1].sourceStartUs)
            #expect(cues[idx].sourceStartUs >= cues[idx - 1].sourceEndUs || cues[idx].sourceStartUs == cues[idx - 1].sourceStartUs)
            #expect(cues[idx].outputStartUs >= cues[idx - 1].outputStartUs)
        }
        #expect(SubtitleGenerator.activeCue(atSourceUs: 800_000, cues: cues)?.text == "甲句")
    }

    @Test("SubtitleGenerator: 尾词时间戳漂移超出时长时保留在末尾 keep 段、末尾为 cut 时排除")
    func subtitleDriftedTailWordFollowsTrailingSegmentStatus() {
        let transcript = Transcript(
            language: "zh",
            model: "test",
            words: [
                Word(text: "漂移尾词", startUs: 9_900_000, endUs: 10_600_000, confidence: 0.9)
            ]
        )
        let keepTail = Timeline(segments: [
            Segment(id: "s1", sourceStartUs: 0, sourceEndUs: 10_000_000, status: .keep, layout: .macWithPip)
        ])
        let (keptCues, _) = SubtitleGenerator.generate(transcript: transcript, timeline: keepTail)
        #expect(keptCues.count == 1)
        #expect(keptCues[0].sourceEndUs <= 10_000_000)

        let cutTail = Timeline(segments: [
            Segment(id: "s1", sourceStartUs: 0, sourceEndUs: 8_000_000, status: .keep, layout: .macWithPip),
            Segment(id: "s2", sourceStartUs: 8_000_000, sourceEndUs: 10_000_000, status: .cut, reason: "尾部删减")
        ])
        let (excludedCues, _) = SubtitleGenerator.generate(transcript: transcript, timeline: cutTail)
        #expect(excludedCues.isEmpty)
    }

    @Test("TimelineSegmentBuilder: 二分索引、默认理由修正与 nextPlayhead 跳过短 cut 段")
    func segmentBuilderLookupReasonAndNextPlayhead() {
        let segments = TimelineSegmentBuilder.buildSegments(
            cuts: [(TimeRange(startUs: 1_000_000, endUs: 1_020_000), "短口误")],
            baseKeepSegments: [],
            sourceDurationUs: 3_000_000,
            defaultLayout: .macWithPip
        )
        #expect(segments.count == 3)
        #expect(segments[0].reason == "保留内容")

        let whole = TimelineSegmentBuilder.buildSegments(
            cuts: [],
            baseKeepSegments: [],
            sourceDurationUs: 3_000_000,
            defaultLayout: .macWithPip
        )
        #expect(whole.count == 1 && whole[0].reason == "完整片段")

        #expect(TimelineSegmentBuilder.segmentIndex(atSourceUs: 0, in: segments) == 0)
        #expect(TimelineSegmentBuilder.segmentIndex(atSourceUs: 1_010_000, in: segments) == 1)
        #expect(TimelineSegmentBuilder.segmentIndex(atSourceUs: 2_500_000, in: segments) == 2)
        #expect(TimelineSegmentBuilder.segment(atSourceUs: 3_000_000, in: segments) == nil)
        #expect(TimelineSegmentBuilder.segmentIndex(atSourceUs: 1_010_000, in: segments.reversed(), assumeSorted: false) == 1)

        // 20ms 的 cut 段短于 33ms 步长，必须准确跳至下一个 keep 段起点 1_020_000。
        let step = TimelineSegmentBuilder.nextPlayhead(
            from: 995_000,
            deltaUs: 33_000,
            in: segments,
            sourceDurationUs: 3_000_000
        )
        #expect(step == .advance(1_020_000))

        let endStep = TimelineSegmentBuilder.nextPlayhead(
            from: 2_990_000,
            deltaUs: 33_000,
            in: segments,
            sourceDurationUs: 3_000_000
        )
        #expect(endStep == .reachedEnd(restartUs: 0))
    }

    @Test("CursorSmoother.CursorEventIndex: 与全量扫描在点击、快捷键、淡出和纯键盘下完全一致")
    func cursorEventIndexMatchesFullState() {
        let events = [
            MouseEvent(tUs: 0, type: .move, x: 0.2, y: 0.2),
            MouseEvent(tUs: 500_000, type: .leftDown, x: 0.4, y: 0.5),
            MouseEvent(tUs: 550_000, type: .leftUp, x: 0.4, y: 0.5),
            MouseEvent(tUs: 1_000_000, type: .keyDown, x: 0.4, y: 0.5, keyCombo: "⌘K")
        ]
        let index = CursorSmoother.buildIndex(from: events)
        for ts in [Int64(0), 600_000, 1_200_000, 5_000_000] {
            #expect(
                CursorSmoother.state(atUs: ts, index: index, idleFadeEnabled: true)
                    == CursorSmoother.state(atUs: ts, events: events, idleFadeEnabled: true)
            )
        }
        let duringRipple = CursorSmoother.state(atUs: 600_000, index: index, idleFadeEnabled: true)
        #expect(duringRipple?.clickRippleProgress != nil)
        #expect(duringRipple?.opacity == 1.0)
        #expect(CursorSmoother.state(atUs: 1_200_000, index: index, idleFadeEnabled: true)?.activeKeystroke == "⌘K")
        #expect(CursorSmoother.state(atUs: 5_000_000, index: index, idleFadeEnabled: true)?.opacity == 0.0)

        let keyOnly = [MouseEvent(tUs: 1_000_000, type: .keyDown, x: 0.5, y: 0.5, keyCombo: "⌘S")]
        let keyIndex = CursorSmoother.buildIndex(from: keyOnly)
        let keyState = CursorSmoother.state(atUs: 1_100_000, index: keyIndex)
        #expect(keyState?.hasPointer == false)
        #expect(keyState?.activeKeystroke == "⌘S")
    }

    @Test("AutoSilenceCutter: 重叠静音拆分保留保护词且全静音场景绝不产出 0 个 keep 段")
    func autoSilenceCutterOverlappingAndAllCutSafety() {
        let words = [Word(text: "保护", startUs: 2_000_000, endUs: 2_500_000, confidence: 0.95)]
        let silences = [
            Silence(startUs: 1_000_000, endUs: 5_000_000),
            Silence(startUs: 1_100_000, endUs: 6_000_000)
        ]
        let split = AutoSilenceCutter.buildTimeline(
            sourceDurationUs: 8_000_000,
            silences: silences,
            words: words,
            minCutSilenceUs: 900_000,
            breathUs: 160_000
        )
        #expect(EDLValidator.validate(timeline: split, sourceDurationUs: 8_000_000).isValid)
        #expect(split.segments.contains { $0.status == .keep && $0.range.contains(2_200_000) })

        // 独立模式：全片静音且 breathUs = 0，必须兜底返回完整 keep 段。
        let standaloneSafe = AutoSilenceCutter.buildTimeline(
            sourceDurationUs: 5_000_000,
            silences: [Silence(startUs: 0, endUs: 5_000_000)],
            words: [],
            minCutSilenceUs: 900_000,
            breathUs: 0
        )
        #expect(standaloneSafe.segments.contains { $0.status == .keep })
        #expect(EDLValidator.validate(timeline: standaloneSafe, sourceDurationUs: 5_000_000).isValid)

        // baseTimeline 模式：已有首尾 cut 与新静音合并后覆盖全片时，必须回退保留 base。
        let base = Timeline(segments: [
            Segment(id: "s1", sourceStartUs: 0, sourceEndUs: 1_500_000, status: .cut, reason: "头"),
            Segment(id: "s2", sourceStartUs: 1_500_000, sourceEndUs: 3_500_000, status: .keep, layout: .macWithPip),
            Segment(id: "s3", sourceStartUs: 3_500_000, sourceEndUs: 5_000_000, status: .cut, reason: "尾")
        ])
        let baseSafe = AutoSilenceCutter.buildTimeline(
            sourceDurationUs: 5_000_000,
            silences: [Silence(startUs: 1_500_000, endUs: 3_500_000)],
            words: [],
            minCutSilenceUs: 900_000,
            breathUs: 0,
            baseTimeline: base
        )
        #expect(baseSafe == base)
    }

    @Test("TimelineSnapshotStore: 损坏 transcript sidecar 在写盘前中止撤销，clearRedoHistory 清空重做栈")
    func snapshotStoreValidatesSidecarAndClearsRedo() throws {
        let pkg = try makeTempPackage(prefix: "fc-snap-corrupt")
        defer { try? FileManager.default.removeItem(at: pkg.root) }

        let initialTimeline = try JSONDecoder().decode(Timeline.self, from: pkg.loadTimelineData())
        let initialTranscript = Transcript(
            language: "zh",
            model: "test",
            words: [Word(text: "原始", startUs: 100_000, endUs: 500_000, confidence: 0.9)]
        )
        try pkg.writeJSON(initialTranscript, to: pkg.transcriptJSON)

        var nextTimeline = initialTimeline
        nextTimeline.zooms[0].scale = 2.1
        var nextTranscript = initialTranscript
        nextTranscript.words[0].text = "修改后"

        let store = TimelineSnapshotStore(package: pkg)
        try store.commit(nextTimeline, sourceDurationUs: SampleSpec.sourceDurationUs, transcript: nextTranscript)

        let timelineBeforeUndo = try Data(contentsOf: pkg.timelineJSON)
        let transcriptBeforeUndo = try Data(contentsOf: pkg.transcriptJSON)
        let snap = try #require(try store.listSnapshots().last)
        let sidecar = snap.deletingPathExtension().appendingPathExtension("transcript")
        let validSidecar = try Data(contentsOf: sidecar)
        try Data("{corrupt".utf8).write(to: sidecar)

        #expect(throws: Error.self) {
            try store.undo()
        }
        #expect(try Data(contentsOf: pkg.timelineJSON) == timelineBeforeUndo)
        #expect(try Data(contentsOf: pkg.transcriptJSON) == transcriptBeforeUndo)
        #expect(try store.listSnapshots().count == 1)

        // 恢复合法 sidecar 后撤销成功，clearRedoHistory 清空 canRedo。
        try validSidecar.write(to: sidecar)
        try store.undo()
        #expect(store.canRedo)
        store.clearRedoHistory()
        #expect(!store.canRedo)
    }
}
