import Foundation
import Testing
@testable import FocusCutCore

/// 静态审查修复回归测试（P0–P2 核心逻辑与边界条件）。
@Suite("AuditFixRegressionTests")
struct AuditFixRegressionTests {

    private func makeTempPackage(prefix: String) throws -> ProjectPackage {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString).focuscut")
        _ = try SampleGenerator.generate(at: root)
        return ProjectPackage(root: root)
    }

    @Test("AutoSilenceCutter: 传入 baseTimeline 时保留既有手动 cut、iosShowcase 布局与用户缩放")
    func autoSilenceCutterPreservesExistingTimeline() {
        let base = Timeline(
            schemaVersion: AppConstants.schemaVersion,
            segments: [
                Segment(id: "seg_0001", sourceStartUs: 0, sourceEndUs: 3_000_000, status: .keep, layout: .iosShowcase, audioFadeUs: 25_000),
                Segment(id: "seg_0002", sourceStartUs: 3_000_000, sourceEndUs: 4_000_000, status: .cut, reason: "手动删词"),
                Segment(id: "seg_0003", sourceStartUs: 4_000_000, sourceEndUs: 10_000_000, status: .keep, layout: .macWithPip, audioFadeUs: 20_000)
            ],
            zooms: [
                Zoom(id: "zoom_user", sourceStartUs: 1_000_000, sourceEndUs: 2_000_000, targetPoint: TargetPoint(x: 0.3, y: 0.4), scale: 1.9, easing: .spring),
                Zoom(id: "zoom_hit", sourceStartUs: 6_500_000, sourceEndUs: 7_500_000, targetPoint: TargetPoint(x: 0.5, y: 0.5), scale: 1.6, easing: .spring)
            ]
        )

        // 无 ≥900ms 静音时应原样返回（不抹掉手动剪辑/缩放/布局）
        let unchanged = AutoSilenceCutter.buildTimeline(
            sourceDurationUs: 10_000_000,
            silences: [Silence(startUs: 5_000_000, endUs: 5_500_000)],
            words: [],
            defaultLayout: .macWithPip,
            baseTimeline: base
        )
        #expect(unchanged == base)

        // 新增 [6.0s, 8.0s] 长静音：应保留 seg_0002 手动 cut、seg_0001 iosShowcase 及 zoom_user，仅剔除落入新 cut 的 zoom_hit
        let merged = AutoSilenceCutter.buildTimeline(
            sourceDurationUs: 10_000_000,
            silences: [Silence(startUs: 6_000_000, endUs: 8_000_000)],
            words: [],
            defaultLayout: .macWithPip,
            baseTimeline: base
        )
        #expect(EDLValidator.validate(timeline: merged, sourceDurationUs: 10_000_000).isValid)
        #expect(merged.segments.contains { $0.status == .keep && $0.sourceStartUs == 0 && $0.sourceEndUs == 3_000_000 && $0.layout == .iosShowcase })
        #expect(merged.segments.contains { $0.status == .cut && $0.sourceStartUs == 3_000_000 && $0.sourceEndUs == 4_000_000 })
        #expect(merged.segments.contains { $0.status == .cut && $0.sourceStartUs > 6_000_000 && $0.sourceEndUs < 8_000_000 })
        #expect(merged.zooms.map(\.id) == ["zoom_user"])
    }

    @Test("EditProposalEngine: 源时间区间删减保留 iosShowcase 布局，连续提交生成唯一 proposalId")
    func editProposalPreservesLayoutAndUniqueIDs() throws {
        let pkg = try makeTempPackage(prefix: "fc-prop-fix")
        defer { try? FileManager.default.removeItem(at: pkg.root) }

        let customTimeline = Timeline(
            schemaVersion: AppConstants.schemaVersion,
            segments: [
                Segment(id: "seg_0001", sourceStartUs: 0, sourceEndUs: 10_000_000, status: .keep, layout: .iosShowcase, audioFadeUs: 20_000),
                Segment(id: "seg_0002", sourceStartUs: 10_000_000, sourceEndUs: SampleSpec.sourceDurationUs, status: .keep, layout: .macWithPip, audioFadeUs: 20_000)
            ],
            zooms: []
        )
        try pkg.writeJSON(customTimeline, to: pkg.timelineJSON)
        try pkg.writeAtomically(Data(), to: pkg.mouseEventsJSONL)

        let fp1 = try ProjectContextExporter.computeFingerprints(package: pkg)
        let prop1 = EditProposal(
            projectFingerprint: fp1.projectFingerprint,
            contextFingerprint: fp1.contextFingerprint,
            summary: "删除 1s-2s",
            cuts: [ProposedCut(sourceStartUs: 1_000_000, sourceEndUs: 2_000_000, reason: "测试删减", confidence: "high")]
        )
        let receipt1 = try EditProposalEngine.submit(prop1, package: pkg, autoApply: true)

        let saved = try JSONDecoder().decode(Timeline.self, from: pkg.loadTimelineData())
        #expect(saved.segments.first?.layout == .iosShowcase)
        #expect(saved.segments.contains { $0.status == .keep && $0.sourceStartUs == 2_000_000 && $0.layout == .iosShowcase })

        let fp2 = try ProjectContextExporter.computeFingerprints(package: pkg)
        let prop2 = EditProposal(
            projectFingerprint: fp2.projectFingerprint,
            contextFingerprint: fp2.contextFingerprint,
            summary: "第二次提案"
        )
        let receipt2 = try EditProposalEngine.submit(prop2, package: pkg, autoApply: false)
        #expect(receipt1.proposalId != receipt2.proposalId)
    }

    @Test("CursorSmoother: 无鼠标指针采样时仍返回纯键盘 keyDown 快捷键")
    func cursorSmootherReturnsKeystrokeWithoutPointerSamples() {
        let keyOnlyEvents = [
            MouseEvent(tUs: 1_000_000, type: .keyDown, x: 0.5, y: 0.5, keyCombo: "⌘S")
        ]
        let state = CursorSmoother.state(atUs: 1_100_000, events: keyOnlyEvents)
        #expect(state != nil)
        #expect(state?.hasPointer == false)
        #expect(state?.opacity == 0.0)
        #expect(state?.activeKeystroke == "⌘S")
    }

    @Test("SubtitleGenerator: sourceStartUs/EndUs 钳制在所属 keep 段内，二分查找命中准确")
    func subtitleClampsSourceBoundsAndBinarySearches() {
        let transcript = Transcript(
            language: "zh",
            model: "test",
            words: [
                Word(text: "跨界词", startUs: 900_000, endUs: 2_200_000, confidence: 0.95),
                Word(text: "第二句。", startUs: 5_000_000, endUs: 6_000_000, confidence: 0.95)
            ]
        )
        let timeline = Timeline(segments: [
            Segment(id: "s1", sourceStartUs: 0, sourceEndUs: 1_000_000, status: .cut, reason: "头"),
            Segment(id: "s2", sourceStartUs: 1_000_000, sourceEndUs: 2_000_000, status: .keep, layout: .macWithPip),
            Segment(id: "s3", sourceStartUs: 2_000_000, sourceEndUs: 4_500_000, status: .cut, reason: "中"),
            Segment(id: "s4", sourceStartUs: 4_500_000, sourceEndUs: 7_000_000, status: .keep, layout: .macWithPip)
        ])

        let (cues, _) = SubtitleGenerator.generate(transcript: transcript, timeline: timeline)
        #expect(cues.count == 2)
        #expect(cues[0].sourceStartUs == 1_000_000)
        #expect(cues[0].sourceEndUs == 2_000_000)

        #expect(SubtitleGenerator.activeCue(atSourceUs: 999_999, cues: cues) == nil)
        #expect(SubtitleGenerator.activeCue(atSourceUs: 1_000_000, cues: cues)?.text == "跨界词")
        #expect(SubtitleGenerator.activeCue(atSourceUs: 2_000_000, cues: cues) == nil)
        #expect(SubtitleGenerator.activeCue(atSourceUs: 5_500_000, cues: cues)?.text == "第二句。")
    }

    @Test("AudioMeasurement.measureSplices: 正确减去非零麦克风 startOffsetUs")
    func measureSplicesRespectsStartOffsetUs() {
        let rate = 1_000
        var samples = [Int32](repeating: 0, count: 4_000)
        // wave 时间 [1.0s, 1.5s) 放置强信号（对应源时间 [1.5s, 2.0s) 当 startOffsetUs = 500_000）
        for i in 1_000..<1_500 {
            samples[i] = 4_000_000
        }
        let wave = PCMWaveFile(sampleRate: rate, channels: 1, bitsPerSample: 24, samples: samples)
        let timeline = Timeline(segments: [
            Segment(id: "s1", sourceStartUs: 0, sourceEndUs: 2_000_000, status: .keep, layout: .macWithPip),
            Segment(id: "s2", sourceStartUs: 2_000_000, sourceEndUs: 2_500_000, status: .cut),
            Segment(id: "s3", sourceStartUs: 2_500_000, sourceEndUs: 4_500_000, status: .keep, layout: .macWithPip)
        ])
        let withOffset = AudioMeasurement.measureSplices(timeline: timeline, wave: wave, startOffsetUs: 500_000)
        #expect(withOffset.cuts.count == 1)
        #expect(withOffset.cuts[0].peakBeforeDbfs > -20.0)
        #expect(withOffset.cuts[0].peakAfterDbfs == -120.0)
    }

    @Test("TimelineSnapshotStore: 联合提交与撤销/重做逐字节还原 timeline.json 和 transcript.json")
    func snapshotStoreUndoesAndRedoesTranscriptSidecar() throws {
        let pkg = try makeTempPackage(prefix: "fc-snap-tx")
        defer { try? FileManager.default.removeItem(at: pkg.root) }

        let initialTimeline = try JSONDecoder().decode(Timeline.self, from: pkg.loadTimelineData())
        let initialTranscript = Transcript(
            language: "zh",
            model: "test",
            words: [Word(text: "原始", startUs: 100_000, endUs: 500_000, confidence: 0.9)]
        )
        try pkg.writeJSON(initialTranscript, to: pkg.transcriptJSON)
        let initialTimelineBytes = try Data(contentsOf: pkg.timelineJSON)
        let initialTranscriptBytes = try Data(contentsOf: pkg.transcriptJSON)

        var nextTimeline = initialTimeline
        nextTimeline.zooms[0].scale = 2.2
        var nextTranscript = initialTranscript
        nextTranscript.words[0].text = "修正后"

        let store = TimelineSnapshotStore(package: pkg)
        try store.commit(nextTimeline, sourceDurationUs: SampleSpec.sourceDurationUs, transcript: nextTranscript)
        #expect(try store.listSnapshots().count == 1)
        #expect(try pkg.loadTranscript().words[0].text == "修正后")

        try store.undo()
        #expect(try Data(contentsOf: pkg.timelineJSON) == initialTimelineBytes)
        #expect(try Data(contentsOf: pkg.transcriptJSON) == initialTranscriptBytes)

        try store.redo()
        #expect(try pkg.loadTranscript().words[0].text == "修正后")
        #expect(try JSONDecoder().decode(Timeline.self, from: pkg.loadTimelineData()).zooms[0].scale == 2.2)
    }

    @Test("FCPXMLExporter: 识别大写 .WAV 音频后缀")
    func fcpxmlDetectsUppercaseWAV() {
        var project = SampleSpec.project
        project.tracks = [Track(id: "t_mic", type: .microphone, file: "media/MIC.WAV", startOffsetUs: 0)]
        let timeline = Timeline(segments: [
            Segment(id: "s1", sourceStartUs: 0, sourceEndUs: 2_000_000, status: .keep, layout: .macWithPip)
        ])
        let xml = FCPXMLExporter.export(
            project: project,
            timeline: timeline,
            projectRootURL: URL(fileURLWithPath: "/tmp/demo.focuscut")
        )
        #expect(xml.contains("hasAudio=\"1\""))
    }
}
