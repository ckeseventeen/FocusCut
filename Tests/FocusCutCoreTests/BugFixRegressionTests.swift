import Foundation
import Testing
@testable import FocusCutCore

/// 针对全项目审查发现的核心缺陷补充回归测试，防止复发。
@Suite("BugFixRegressionTests")
struct BugFixRegressionTests {

    @Test("C-12 / C-13 / M-03: RoughCutApplier 不吞相邻保留词、不因漂移时间戳崩溃、拒绝越界索引")
    func roughCutBoundarySafetyAndClamping() throws {
        // 词 1 被删除；词 2（30ms 短词）与词 3 紧随其后；尾词时间戳漂移超过 sourceDurationUs
        let words = [
            Word(text: "开头", startUs: 100_000, endUs: 700_000, confidence: 0.95),
            Word(text: "嗯", startUs: 800_000, endUs: 1_000_000, confidence: 0.85),
            Word(text: "好", startUs: 1_010_000, endUs: 1_030_000, confidence: 0.92),
            Word(text: "继续", startUs: 1_030_000, endUs: 1_400_000, confidence: 0.94),
            Word(text: "尾词", startUs: 1_800_000, endUs: 2_300_000, confidence: 0.90)
        ]
        let transcript = Transcript(language: "zh", model: "whisper", words: words, silences: [])
        let base = Timeline(segments: [
            Segment(id: "seg_0001", sourceStartUs: 0, sourceEndUs: 1_000_000, status: .keep, layout: .macWithPip, audioFadeUs: 15_000),
            Segment(id: "seg_0002", sourceStartUs: 1_000_000, sourceEndUs: 2_000_000, status: .keep, layout: .iosShowcase, audioFadeUs: 25_000)
        ])

        let suggestion = RoughCutSuggestion(actions: [
            .cutWordRange(startIndex: 1, endIndex: 1, reason: "口头禅"),
            // 漂移尾词切点不能触发 ClosedRange 崩溃
            .cutWordRange(startIndex: 4, endIndex: 4, reason: "结尾废话"),
            // 越界与倒序索引应被忽略，绝不误删首尾正常词
            .cutWordRange(startIndex: 15, endIndex: 18, reason: "幻觉越界"),
            .cutWordRange(startIndex: 3, endIndex: 1, reason: "倒序")
        ], summary: "回归测试")

        let (timeline, _) = try RoughCutApplier.apply(
            suggestion,
            to: transcript,
            baseTimeline: base,
            sourceDurationUs: 2_000_000
        )

        #expect(EDLValidator.validate(timeline: timeline, sourceDurationUs: 2_000_000).isValid)
        let cuts = timeline.segments.filter { $0.status == .cut }
        for cut in cuts {
            // 保留词 0、短保留词 2、保留词 3 均不可被切到
            #expect(!cut.range.overlaps(words[0].range))
            #expect(!cut.range.overlaps(words[2].range))
            #expect(!cut.range.overlaps(words[3].range))
        }
        // M-04：原有 .iosShowcase 布局与自定义 fade 得以保留
        let iosKeeps = timeline.segments.filter { $0.status == .keep && $0.layout == .iosShowcase }
        #expect(!iosKeeps.isEmpty)
        #expect(iosKeeps.allSatisfy { $0.audioFadeUs == 25_000 })
    }

    @Test("M-02: baseTimeline 中存在越界起点 cut 时 buildSegments 不产出重复重叠 keep 段")
    func roughCutOutOfBoundsExistingCutDoesNotDuplicateKeep() throws {
        let base = Timeline(segments: [
            Segment(id: "seg_0001", sourceStartUs: 0, sourceEndUs: 2_000_000, status: .keep, layout: .macWithPip),
            Segment(id: "seg_0002", sourceStartUs: 2_000_000, sourceEndUs: 2_500_000, status: .cut)
        ])
        let transcript = Transcript(language: "zh", model: "none", words: [], silences: [])
        let (timeline, _) = try RoughCutApplier.apply(
            RoughCutSuggestion(actions: []),
            to: transcript,
            baseTimeline: base,
            sourceDurationUs: 2_000_000
        )
        #expect(EDLValidator.validate(timeline: timeline, sourceDurationUs: 2_000_000).isValid)
        #expect(timeline.segments.count == 1)
    }

    @Test("H-01: AutoSilenceCutter 保护完全落在长静音内部的保留词")
    func autoSilenceCutterProtectsInteriorWord() {
        let silence = Silence(startUs: 1_000_000, endUs: 3_500_000)
        let interiorWord = Word(text: "好", startUs: 1_400_000, endUs: 1_600_000, confidence: 0.9)
        let timeline = AutoSilenceCutter.buildTimeline(
            sourceDurationUs: 4_000_000,
            silences: [silence],
            words: [interiorWord]
        )

        #expect(EDLValidator.validate(timeline: timeline, sourceDurationUs: 4_000_000).isValid)
        let cuts = timeline.segments.filter { $0.status == .cut }
        #expect(!cuts.isEmpty)
        for cut in cuts {
            #expect(!cut.range.overlaps(interiorWord.range))
        }
    }

    @Test("M-05: CutSnapper 在右半侧被阻塞时仍能找到左侧安全空隙")
    func cutSnapperFindsUnblockedLeftSubInterval() {
        let silence = Silence(startUs: 0, endUs: 1_000_000)
        let words = [
            Word(text: "中", startUs: 200_000, endUs: 300_000, confidence: 0.9),
            Word(text: "右", startUs: 300_000, endUs: 1_200_000, confidence: 0.9)
        ]
        let outcome = CutSnapper.snap(candidateUs: 500_000, silences: [silence], protectedWords: words)
        guard case .snapped(let cutUs, _) = outcome else {
            Issue.record("预期在 [0, 200_000) 内吸附成功，实际：\(outcome)")
            return
        }
        #expect(cutUs >= 0 && cutUs < 200_000)
    }

    @Test("H-07 / M-06: SilenceDetector 拦截平坦低底噪，且不吞 EOF 响声、不产重叠静音")
    func silenceDetectorFlatNoiseAndNonOverlapping() {
        // 平坦低底噪（-40dBFS + -36dBFS 轻声，动态范围 4dB < 10dB）应拒绝误检
        let flatSpec = SyntheticAudioSpec(
            durationUs: 2_000_000,
            startOffsetUs: 0,
            toneAmplitude: 0.016,    // ~ -36 dBFS
            silenceAmplitude: 0.010, // -40 dBFS（低于 -38 阈值但平坦无起伏）
            silences: [TimeRange(startUs: 500_000, endUs: 1_500_000)]
        )
        #expect(SilenceDetector.detect(in: SyntheticAudio.render(flatSpec)).isEmpty)

        // 两个相隔 21ms 的静音精修后绝不重叠
        let closeSpec = SyntheticAudioSpec(
            durationUs: 2_000_000,
            startOffsetUs: 0,
            silences: [
                TimeRange(startUs: 200_000, endUs: 600_000),
                TimeRange(startUs: 621_000, endUs: 1_100_000)
            ]
        )
        let detected = SilenceDetector.detect(in: SyntheticAudio.render(closeSpec))
        for i in 1..<max(1, detected.count) where detected.count > 1 {
            #expect(detected[i - 1].endUs <= detected[i].startUs)
        }
    }

    @Test("H-06 / H-17: AudioCrossfadeRenderer 不在无缝 keep 间插静音坑，首尾 cut 施加淡化并支持 startOffsetUs")
    func crossfadeContiguousKeepAndStartOffset() {
        let wave = SyntheticAudio.render(SyntheticAudioSpec(
            durationUs: 2_000_000,
            startOffsetUs: 0,
            toneAmplitude: 0.5,
            silences: []
        ))
        // 两段连续无剪断的 keep 交界处不应衰减到 0
        let contiguous = Timeline(segments: [
            Segment(id: "s1", sourceStartUs: 0, sourceEndUs: 1_000_000, status: .keep, layout: .macWithPip),
            Segment(id: "s2", sourceStartUs: 1_000_000, sourceEndUs: 2_000_000, status: .keep, layout: .iosShowcase)
        ])
        let rendered = AudioCrossfadeRenderer.render(timeline: contiguous, wave: wave)
        let seamFrame = rendered.frameIndex(forUs: 1_000_000)
        #expect(rendered.peak(inFrames: (seamFrame - 50)..<(seamFrame + 50)) > wave.fullScale / 4)

        // 首段为 cut 时，首个 keep 头部必须从 0 淡入
        let leadingCut = Timeline(segments: [
            Segment(id: "s1", sourceStartUs: 0, sourceEndUs: 500_000, status: .cut),
            Segment(id: "s2", sourceStartUs: 500_000, sourceEndUs: 2_000_000, status: .keep, layout: .macWithPip)
        ])
        let faded = AudioCrossfadeRenderer.render(timeline: leadingCut, wave: wave)
        #expect(faded.samples.first == 0)

        // startOffsetUs = 500ms 时，输出前 500ms 应为静音以对齐视频
        let offsetTimeline = Timeline(segments: [
            Segment(id: "s1", sourceStartUs: 0, sourceEndUs: 2_500_000, status: .keep, layout: .macWithPip)
        ])
        let shifted = AudioCrossfadeRenderer.render(timeline: offsetTimeline, wave: wave, startOffsetUs: 500_000)
        let leadFrames = shifted.frameIndex(forUs: 480_000)
        #expect(shifted.peak(inFrames: 0..<leadFrames) == 0)
        #expect(shifted.durationUs == 2_500_000)
        #expect(shifted.peak(inFrames: shifted.frameIndex(forUs: 600_000)..<shifted.frameIndex(forUs: 800_000)) > wave.fullScale / 4)
    }

    @Test("音轨混音保留时间线长度，并为多路输入留出峰值余量")
    func audioRendererMixesTracksWithoutClipping() {
        let level: Int32 = 6_710_000
        let wave = PCMWaveFile(
            sampleRate: 48_000,
            channels: 1,
            bitsPerSample: 24,
            samples: [Int32](repeating: level, count: 4_800)
        )
        let timeline = Timeline(segments: [
            Segment(id: "s1", sourceStartUs: 0, sourceEndUs: 100_000, status: .keep, layout: .macWithPip)
        ])

        let mixed = AudioCrossfadeRenderer.render(
            timeline: timeline,
            sources: [
                .init(wave: wave),
                .init(wave: wave)
            ]
        )
        #expect(mixed.durationUs == 100_000)
        #expect(mixed.samples.first == level)
        #expect(mixed.peak(inFrames: 0..<mixed.frameCount) <= mixed.fullScale)
    }

    @Test("H-03: EDLValidator 对 Int64.min 极端非法时间不发生整数溢出崩溃")
    func validatorHandlesInt64MinWithoutOverflow() {
        let broken = Timeline(segments: [
            Segment(id: "s1", sourceStartUs: 0, sourceEndUs: Int64.min, status: .keep, layout: .macWithPip),
            Segment(id: "s2", sourceStartUs: 100, sourceEndUs: 200, status: .keep, layout: .macWithPip)
        ])
        let result = EDLValidator.validate(timeline: broken, sourceDurationUs: 1_000)
        #expect(!result.isValid)
        #expect(result.errors.contains { $0.code == .segmentsHaveGap })
    }

    @Test("H-04 / H-05: FCPXMLExporter 输出无空洞 spine 并挂接独立 mic.wav 音轨")
    func fcpxmlGaplessSpineAndSeparateMicTrack() {
        let project = Project(
            createdAt: "2026-12-12T00:00:00Z",
            state: .ready,
            canvas: Canvas(width: 1920, height: 1080, fps: 60),
            style: SampleSpec.project.style,
            tracks: [
                Track(id: "t_mac", type: .macScreen, file: "media/mac_screen.mov", startOffsetUs: 0),
                Track(id: "t_mic", type: .microphone, file: "media/mic.wav", startOffsetUs: 50_000)
            ],
            sourceDurationUs: 5_000_000
        )
        let timeline = Timeline(segments: [
            Segment(id: "s1", sourceStartUs: 0, sourceEndUs: 1_010_000, status: .keep, layout: .macWithPip),
            Segment(id: "s2", sourceStartUs: 1_010_000, sourceEndUs: 1_500_000, status: .cut),
            Segment(id: "s3", sourceStartUs: 1_500_000, sourceEndUs: 2_510_000, status: .keep, layout: .macWithPip),
            Segment(id: "s4", sourceStartUs: 2_510_000, sourceEndUs: 3_520_000, status: .keep, layout: .macWithPip)
        ])
        let xml = FCPXMLExporter.export(
            project: project,
            timeline: timeline,
            projectRootURL: URL(fileURLWithPath: "/tmp/Demo.focuscut")
        )
        // 3 段各 61 帧 → 偏移依次为 0s、61/60s、122/60s，总时长 183/60s（无空洞）
        #expect(xml.contains("duration=\"183/60s\""))
        #expect(xml.contains("offset=\"61/60s\""))
        #expect(xml.contains("offset=\"122/60s\""))
        // 独立麦克风轨 r3 与 lane="-1" 已挂载
        #expect(xml.contains("id=\"r3\""))
        #expect(xml.contains("media/mic.wav"))
        #expect(xml.contains("ref=\"r3\" lane=\"-1\""))
    }

    @Test("M-07: ZoomClusterer 忽略被 cut 删掉的点击，不产生幽灵缩放也不拉偏保留段焦点")
    func zoomClustererIgnoresDeletedSegmentClicks() {
        let events = [
            MouseEvent(tUs: 2_500_000, type: .leftDown, x: 0.2, y: 0.2),
            // 落在 cut 段内的点击，不应合并进 keep 1 也不应外扩生成幽灵缩放
            MouseEvent(tUs: 3_200_000, type: .leftDown, x: 0.9, y: 0.9),
            MouseEvent(tUs: 5_000_000, type: .leftDown, x: 0.8, y: 0.8)
        ]
        let keepRanges = [
            TimeRange(startUs: 0, endUs: 3_000_000),
            TimeRange(startUs: 8_000_000, endUs: 10_000_000)
        ]
        let zooms = ZoomClusterer.generateZooms(from: events, sourceDurationUs: 10_000_000, keepRanges: keepRanges)
        #expect(zooms.count == 1)
        if let first = zooms.first {
            #expect(abs(first.targetPoint.x - 0.2) < 1e-6)
            #expect(abs(first.targetPoint.y - 0.2) < 1e-6)
        }
    }

    @Test("M-08: MediaIntegrity 拒绝路径穿越与空清单绕过")
    func mediaIntegrityBlocksTraversalAndEmptyManifest() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("fc-integrity-\(UUID().uuidString)")
        let pkg = ProjectPackage(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: pkg.mediaDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pkg.derivedDirectory, withIntermediateDirectories: true)

        try Data("hello".utf8).write(to: pkg.mediaDirectory.appendingPathComponent("mic.wav"))

        // 空清单必须失败（media/ 下存在未记录文件）
        try pkg.writeJSON([String: String](), to: MediaIntegrity.manifestURL(in: pkg))
        #expect(throws: MediaIntegrityError.unexpectedMediaFile("media/mic.wav")) {
            try MediaIntegrity.verify(in: pkg)
        }

        // 路径穿越键名必须被拒绝
        try pkg.writeJSON(["../outside.txt": "deadbeef"], to: MediaIntegrity.manifestURL(in: pkg))
        #expect(throws: MediaIntegrityError.invalidManifestPath("../outside.txt")) {
            try MediaIntegrity.verify(in: pkg)
        }
    }

    @Test("M-18: AudioMeasurement.measureSplices 窗口钳制在所属 keep 段内，不被短段外的 cut 噪音误伤")
    func spliceMeasurementClampsToShortKeepSegment() {
        // [0, 1s) 有大音量（被 cut）；[1s, 1.01s) 10ms 纯静音 keep；[1.01s, 2s) cut；[2s, 3s) 纯静音 keep
        let wave = SyntheticAudio.render(SyntheticAudioSpec(
            durationUs: 3_000_000,
            startOffsetUs: 0,
            toneAmplitude: 0.6,
            silenceAmplitude: 0.0005,
            silences: [
                TimeRange(startUs: 1_000_000, endUs: 3_000_000)
            ]
        ))
        let timeline = Timeline(segments: [
            Segment(id: "s1", sourceStartUs: 0, sourceEndUs: 1_000_000, status: .cut),
            Segment(id: "s2", sourceStartUs: 1_000_000, sourceEndUs: 1_010_000, status: .keep, layout: .macWithPip),
            Segment(id: "s3", sourceStartUs: 1_010_000, sourceEndUs: 2_000_000, status: .cut),
            Segment(id: "s4", sourceStartUs: 2_000_000, sourceEndUs: 3_000_000, status: .keep, layout: .macWithPip)
        ])
        let report = AudioMeasurement.measureSplices(timeline: timeline, wave: wave)
        #expect(report.cuts.count == 1)
        #expect(!report.hasFailure)
    }
}
