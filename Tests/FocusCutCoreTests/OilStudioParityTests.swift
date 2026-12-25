import Foundation
import Testing
@testable import FocusCutCore

@Suite("Oil Studio 对标增强测试")
struct OilStudioParityTests {

    @Test("口头禅整词匹配（不误伤 summer/other）、口吃重复与操作重叠保护")
    func fillerWordDetectionAndSafety() throws {
        let words = [
            Word(text: "summer", startUs: 100_000, endUs: 400_000, confidence: 0.95),
            Word(text: "other", startUs: 450_000, endUs: 700_000, confidence: 0.95),
            Word(text: "嗯", startUs: 900_000, endUs: 1_100_000, confidence: 0.90),
            Word(text: "然后", startUs: 1_200_000, endUs: 1_450_000, confidence: 0.92),
            Word(text: "打开", startUs: 1_600_000, endUs: 1_850_000, confidence: 0.96),
            Word(text: "打开", startUs: 1_900_000, endUs: 2_150_000, confidence: 0.96),
            Word(text: "um,", startUs: 5_000_000, endUs: 5_200_000, confidence: 0.88),
            Word(text: "保存。", startUs: 5_300_000, endUs: 5_600_000, confidence: 0.95)
        ]
        let transcript = Transcript(
            language: "zh",
            model: "test",
            words: words,
            silences: [
                Silence(startUs: 750_000, endUs: 890_000),
                Silence(startUs: 1_110_000, endUs: 1_190_000)
            ]
        )
        let events = [
            MouseEvent(tUs: 5_100_000, type: .leftDown, x: 0.5, y: 0.5)
        ]
        let candidates = FillerWordDetector.detect(in: transcript, mouseEvents: events)

        // summer / other 不应误匹配
        #expect(!candidates.contains { $0.text == "summer" || $0.text == "other" })
        #expect(candidates.contains { $0.text == "嗯" && $0.category == .certain && $0.recommendedDecision == "cut" })
        #expect(candidates.contains { $0.text == "然后" && $0.category == .contextual && $0.recommendedDecision == "keep" })
        #expect(candidates.contains { $0.wordIndex == 5 && $0.category == .stutterRepeat })
        #expect(candidates.contains { $0.text == "um," && $0.overlapsActivity && $0.recommendedDecision == "review" })

        let suggestion = FillerWordDetector.buildRoughCutSuggestion(from: transcript, mouseEvents: events)
        #expect(!suggestion.actions.isEmpty)
        let baseTimeline = Timeline(segments: [
            Segment(id: "seg_0001", sourceStartUs: 0, sourceEndUs: 6_000_000, status: .keep, layout: .macWithPip)
        ])
        let (newTimeline, _) = try RoughCutApplier.apply(
            suggestion,
            to: transcript,
            baseTimeline: baseTimeline,
            sourceDurationUs: 6_000_000
        )
        #expect(EDLValidator.validate(timeline: newTimeline, sourceDurationUs: 6_000_000).isValid)
        // 重叠点击的 um, 应被保护（保留）
        let umKeep = newTimeline.segments.contains { $0.status == .keep && $0.range.contains(5_100_000) }
        #expect(umKeep)
    }

    @Test("字幕映射剪后成片时间、清理语气词并输出标准 SRT 时间戳")
    func subtitleGenerationAndSRTFormatting() {
        let words = [
            Word(text: "你好", startUs: 200_000, endUs: 500_000, confidence: 0.95),
            Word(text: "嗯", startUs: 520_000, endUs: 700_000, confidence: 0.90),
            Word(text: "FocusCut。", startUs: 720_000, endUs: 1_100_000, confidence: 0.96),
            Word(text: "废话", startUs: 1_500_000, endUs: 2_000_000, confidence: 0.90),
            Word(text: "继续。", startUs: 3_200_000, endUs: 3_800_000, confidence: 0.95)
        ]
        let transcript = Transcript(language: "zh", model: "test", words: words)
        let timeline = Timeline(segments: [
            Segment(id: "seg_1", sourceStartUs: 0, sourceEndUs: 1_200_000, status: .keep, layout: .macWithPip),
            Segment(id: "seg_2", sourceStartUs: 1_200_000, sourceEndUs: 3_000_000, status: .cut, reason: "重录"),
            Segment(id: "seg_3", sourceStartUs: 3_000_000, sourceEndUs: 4_000_000, status: .keep, layout: .macWithPip)
        ])

        let (cues, diagnostics) = SubtitleGenerator.generate(transcript: transcript, timeline: timeline)
        #expect(cues.count == 2)
        #expect(diagnostics.strippedFillerCount == 1)
        #expect(!cues.contains { $0.text.contains("废话") })
        #expect(!cues[0].text.contains("嗯"))
        // 源时间 3.2s 减去 1.8s 剪除段 = 成片时间 1.4s
        #expect(cues[1].outputStartUs == 1_400_000)

        let srt = SubtitleGenerator.formatSRT(cues)
        #expect(srt.contains("00:00:00,200 --> 00:00:01,100"))
        #expect(srt.contains("00:00:01,400 --> 00:00:02,000"))
    }

    @Test("章节生成优先复用提词器遥测并正确映射到成片时间")
    func chapterGenerationFromTelemetryAndSilences() {
        let timeline = Timeline(segments: [
            Segment(id: "seg_1", sourceStartUs: 0, sourceEndUs: 10_000_000, status: .keep, layout: .macWithPip),
            Segment(id: "seg_2", sourceStartUs: 10_000_000, sourceEndUs: 15_000_000, status: .cut, reason: "停顿"),
            Segment(id: "seg_3", sourceStartUs: 15_000_000, sourceEndUs: 30_000_000, status: .keep, layout: .macWithPip)
        ])
        let telemetry = PrompterTelemetry(
            chapterMarkers: [
                PrompterChapterMarker(title: "功能演示", timeUs: 20_000_000)
            ]
        )
        let chapters = ChapterGenerator.generate(
            timeline: timeline,
            transcript: nil,
            script: ScriptDocument(title: "开场白", rawMarkdown: "", sentences: [], chapters: ["开场白"]),
            telemetry: telemetry
        )
        #expect(chapters.count == 2)
        #expect(chapters[0].outputStartUs == 0)
        #expect(chapters[1].title == "功能演示")
        #expect(chapters[1].outputStartUs == 15_000_000)
        let yt = ChapterGenerator.formatYouTubeTimestamps(chapters)
        #expect(yt.contains("00:00 开场白"))
        #expect(yt.contains("00:15 功能演示"))
    }

    @Test("无操作空档裁剪保留缓冲且绝不切词")
    func idleGapDetectionAndTrim() {
        let words = [
            Word(text: "开始", startUs: 200_000, endUs: 600_000, confidence: 0.95),
            Word(text: "结束", startUs: 6_200_000, endUs: 6_800_000, confidence: 0.95)
        ]
        let events = [
            MouseEvent(tUs: 800_000, type: .leftDown, x: 0.3, y: 0.4),
            MouseEvent(tUs: 6_000_000, type: .leftDown, x: 0.7, y: 0.4)
        ]
        let gaps = IdleGapDetector.detect(
            sourceDurationUs: 7_000_000,
            mouseEvents: events,
            words: words,
            thresholdUs: 1_500_000,
            keepPaddingUs: 400_000
        )
        #expect(gaps.count == 1)
        #expect(gaps[0].savedUs > 3_000_000)

        let base = Timeline(segments: [
            Segment(id: "seg_1", sourceStartUs: 0, sourceEndUs: 7_000_000, status: .keep, layout: .macWithPip)
        ])
        let (trimmed, _) = IdleGapDetector.buildTimeline(
            sourceDurationUs: 7_000_000,
            baseTimeline: base,
            mouseEvents: events,
            words: words,
            silences: []
        )
        #expect(EDLValidator.validate(timeline: trimmed, sourceDurationUs: 7_000_000).isValid)
        #expect(trimmed.timelineDurationUs < base.timelineDurationUs)
    }

    @Test("光标静止淡出与滚动点击缩放过滤")
    func cursorIdleFadeAndScrollZoomFilter() throws {
        let events = [
            MouseEvent(tUs: 0, type: .move, x: 0.2, y: 0.2),
            MouseEvent(tUs: 500_000, type: .leftDown, x: 0.2, y: 0.2),
            MouseEvent(tUs: 5_000_000, type: .move, x: 0.6, y: 0.6)
        ]
        let early = CursorSmoother.state(atUs: 1_000_000, events: events, idleFadeEnabled: true)
        let faded = CursorSmoother.state(atUs: 4_000_000, events: events, idleFadeEnabled: true)
        let revived = CursorSmoother.state(atUs: 5_050_000, events: events, idleFadeEnabled: true)
        #expect((early?.opacity ?? 0) == 1.0)
        #expect((faded?.opacity ?? 1) == 0.0)
        #expect((revived?.opacity ?? 0) == 1.0)

        let scrollEvents = [
            MouseEvent(tUs: 1_000_000, type: .scroll, x: 0.5, y: 0.5, deltaY: -4),
            MouseEvent(tUs: 1_150_000, type: .leftDown, x: 0.5, y: 0.5),
            MouseEvent(tUs: 4_000_000, type: .leftDown, x: 0.3, y: 0.3)
        ]
        let filtered = ZoomClusterer.generateZooms(
            from: scrollEvents,
            sourceDurationUs: 10_000_000,
            filterScrollClicks: true,
            minDurationUs: AppConstants.zoomMinEffectiveDurationUs
        )
        #expect(filtered.count == 1)
        let firstZoom = try #require(filtered.first)
        #expect(abs(firstZoom.targetPoint.x - 0.3) < 0.01)
    }

    @Test("双指纹提案校验、风险标记、打码落盘与体检器")
    func agentProposalAndAuditEndToEnd() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("fc-agent-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        _ = try SampleGenerator.generate(at: tmp)
        let pkg = ProjectPackage(root: tmp)
        let mediaHashesBefore = try MediaIntegrity.computeChecksums(in: pkg)

        let ctx = try ProjectContextExporter.export(package: pkg)
        #expect(!ctx.projectFingerprint.isEmpty)
        #expect(!ctx.contextFingerprint.isEmpty)

        // 过期指纹必须被拒绝
        let stale = EditProposal(
            projectFingerprint: "bad_fp",
            contextFingerprint: ctx.contextFingerprint,
            summary: "过期提案"
        )
        let staleReport = try EditProposalEngine.validate(stale, package: pkg)
        #expect(!staleReport.ok)
        #expect(!staleReport.fingerprintMatched)

        // 正常提案：含打码 + 1 条 1s 删减
        let redaction = RedactionRegion(
            id: "r1",
            sourceStartUs: 1_000_000,
            sourceEndUs: 3_000_000,
            x: 0.1,
            y: 0.2,
            width: 0.3,
            height: 0.1,
            style: .mosaic,
            label: "Token"
        )
        let validProposal = EditProposal(
            projectFingerprint: ctx.projectFingerprint,
            contextFingerprint: ctx.contextFingerprint,
            summary: "新增打码与删减",
            cuts: [ProposedCut(sourceStartUs: 1_000_000, sourceEndUs: 2_000_000, category: "idle", reason: "等待")],
            redactions: [redaction]
        )
        let receipt = try EditProposalEngine.submit(validProposal, package: pkg, autoApply: true, applyUncheckedReviewItems: true)
        #expect(receipt.applied)
        #expect(FileManager.default.fileExists(atPath: receipt.storedPath))
        let loadedRedactions = try pkg.loadRedactions()
        #expect(loadedRedactions == [redaction])

        let audit = try ProjectAuditor.audit(package: pkg)
        #expect(audit.errorCount == 0)

        // D4：media/ 原始素材 SHA-256 逐字节未变
        let mediaHashesAfter = try MediaIntegrity.computeChecksums(in: pkg)
        #expect(mediaHashesBefore == mediaHashesAfter)
    }

    @Test("旧版 project.json Style 缺少新开关时向后兼容解码")
    func styleBackwardCompatibilityDecoding() throws {
        let legacyJSON = """
        {
          "wallpaper": "gradient_midnight",
          "paddingPx": 64,
          "cornerRadiusPx": 20,
          "portraitMode": "blur_background",
          "iosBezelEnabled": true
        }
        """
        let style = try JSONDecoder().decode(Style.self, from: Data(legacyJSON.utf8))
        #expect(style.subtitlesBurnEnabled == false)
        #expect(style.cursorIdleFadeEnabled == true)
        #expect(style.portraitShrinkOnZoom == true)
    }

    @Test("Whisper Token 合并吸附尾随标点并拼接英文 BPE 子词，且不误伤中文叠词")
    func whisperTokenMergerAndChineseReduplicationProtection() {
        let rawTokens = [
            WhisperRawToken(text: ",", fromMs: 100, toMs: 120),
            WhisperRawToken(text: "Hello", fromMs: 500, toMs: 800),
            WhisperRawToken(text: ",", fromMs: 800, toMs: 850),
            WhisperRawToken(text: " world", fromMs: 900, toMs: 1200),
            WhisperRawToken(text: "A", fromMs: 1300, toMs: 1400),
            WhisperRawToken(text: "2", fromMs: 1400, toMs: 1550),
            WhisperRawToken(text: "陆", fromMs: 1600, toMs: 1700),
            WhisperRawToken(text: "陆", fromMs: 1750, toMs: 1850),
            WhisperRawToken(text: "续", fromMs: 1860, toMs: 1960),
            WhisperRawToken(text: "续", fromMs: 1980, toMs: 2100),
            WhisperRawToken(text: "D", fromMs: 2200, toMs: 2280),
            WhisperRawToken(text: "oc", fromMs: 2280, toMs: 2450),
            WhisperRawToken(text: "。", fromMs: 2450, toMs: 2500)
        ]
        let merged = WhisperTokenMerger.mergeTokens(
            rawTokens,
            startOffsetUs: 0,
            maxDurationUs: 10_000_000
        )
        #expect(merged.map(\.text) == ["Hello,", "world", "A2", "陆", "陆", "续", "续", "Doc。"])

        let transcript = Transcript(language: "zh", model: "ggml-large-v3-turbo-q5_0", words: merged)
        let fillers = FillerWordDetector.detect(in: transcript)
        #expect(fillers.isEmpty)

        // 英文单/多字母口吃与中文多字词口吃仍正常检出
        let stutterWords = [
            Word(text: "the", startUs: 100_000, endUs: 250_000, confidence: 0.9),
            Word(text: "the", startUs: 300_000, endUs: 450_000, confidence: 0.9),
            Word(text: "然后", startUs: 600_000, endUs: 800_000, confidence: 0.9),
            Word(text: "然后", startUs: 850_000, endUs: 1_050_000, confidence: 0.9)
        ]
        let stutterFillers = FillerWordDetector.detect(in: Transcript(language: "zh", model: "test", words: stutterWords))
        #expect(stutterFillers.contains { $0.wordIndex == 1 && $0.category == .stutterRepeat })
        #expect(stutterFillers.contains { $0.wordIndex == 3 && $0.category == .stutterRepeat })
    }

    @Test("章节标题自动剔除句首与句尾游离标点")
    func chapterTitleTrimsStrayPunctuation() {
        let timeline = Timeline(segments: [
            Segment(id: "seg_1", sourceStartUs: 0, sourceEndUs: 20_000_000, status: .keep, layout: .macWithPip)
        ])
        let transcript = Transcript(
            language: "zh",
            model: "test",
            words: [
                Word(text: "，", startUs: 100_000, endUs: 150_000, confidence: 0.9),
                Word(text: "大家好，", startUs: 200_000, endUs: 600_000, confidence: 0.9),
                Word(text: "开始演示，", startUs: 650_000, endUs: 1_200_000, confidence: 0.9)
            ]
        )
        let chapters = ChapterGenerator.generate(
            timeline: timeline,
            transcript: transcript,
            script: nil,
            telemetry: nil
        )
        #expect(chapters.count == 1)
        #expect(chapters[0].title == "大家好，开始演示")
    }
}
