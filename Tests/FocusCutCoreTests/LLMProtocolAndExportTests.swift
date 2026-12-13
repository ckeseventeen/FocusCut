import Foundation
import Testing
@testable import FocusCutCore

/// LLM 粗剪应用器、限流器、FCPXML 导出、磁盘估算与旧模型向后兼容性测试。
@Suite("LLMProtocolAndExportTests")
struct LLMProtocolAndExportTests {

    @Test("RoughCutApplier: 删词吸附静音保护相邻词 + 拼写修正，产出通过 EDLValidator")
    func roughCutApplierRespectsBoundariesAndValidates() throws {
        let words = [
            Word(text: "今天", startUs: 200_000, endUs: 500_000, confidence: 0.95),
            Word(text: "嗯那个", startUs: 600_000, endUs: 1_100_000, confidence: 0.85),
            Word(text: "讲", startUs: 1_500_000, endUs: 1_800_000, confidence: 0.92),
            Word(text: "ScreeCaptureKit", startUs: 1_850_000, endUs: 2_300_000, confidence: 0.80)
        ]
        let silences = [
            Silence(startUs: 510_000, endUs: 590_000),
            Silence(startUs: 1_120_000, endUs: 1_480_000)
        ]
        let transcript = Transcript(language: "zh", model: "apple_on_device", words: words, silences: silences)
        let base = Timeline(segments: [
            Segment(id: "seg_0001", sourceStartUs: 0, sourceEndUs: 3_000_000, status: .keep, layout: .macWithPip)
        ])

        let suggestion = RoughCutSuggestion(
            actions: [
                .cutWordRange(startIndex: 1, endIndex: 1, reason: "口头禅"),
                .replaceText(wordIndex: 3, corrected: "ScreenCaptureKit")
            ],
            summary: "删除口误并修正框架名"
        )

        let (timeline, updatedTranscript) = try RoughCutApplier.apply(
            suggestion,
            to: transcript,
            baseTimeline: base,
            sourceDurationUs: 3_000_000
        )

        #expect(updatedTranscript.words[3].text == "ScreenCaptureKit")
        let result = EDLValidator.validate(timeline: timeline, sourceDurationUs: 3_000_000)
        #expect(result.isValid)
        #expect(timeline.segments.contains { $0.status == .cut })

        // 保留词不得落入 cut 段内部
        let cutSegs = timeline.segments.filter { $0.status == .cut }
        for cut in cutSegs {
            #expect(!cut.range.overlaps(words[0].range))
            #expect(!cut.range.overlaps(words[2].range))
        }
    }

    @Test("LLMUsageLimiter: 达到上限后拒绝继续调用")
    func usageLimiterEnforcesQuota() async throws {
        let limiter = LLMUsageLimiter(maxCalls: 2)
        try await limiter.consumeQuota()
        try await limiter.consumeQuota()
        #expect(await limiter.remainingCalls == 0)

        await #expect(throws: LLMError.callLimitExceeded(limit: 2)) {
            try await limiter.consumeQuota()
        }
    }

    @Test("FCPXMLExporter: 输出有效 XML 结构并正确映射 keep 段与 zoom marker")
    func fcpxmlExportContainsClipsAndMarkers() {
        let xml = FCPXMLExporter.export(
            project: SampleSpec.project,
            timeline: SampleSpec.timeline,
            projectRootURL: URL(fileURLWithPath: "/tmp/Demo.focuscut")
        )

        #expect(xml.contains("<?xml version=\"1.0\""))
        #expect(xml.contains("<fcpxml version=\"1.10\">"))
        #expect(xml.contains("<asset-clip"))
        #expect(xml.contains("<marker"))
        #expect(xml.contains("media/mac_screen.wav"))
    }

    @Test("DiskEstimator: 空间不足时拒绝开录并带明晰数值")
    func diskPreflightRejectsInsufficientDisk() {
        let report = DiskEstimator.preflight(
            trackTypes: [.macScreen, .camera, .microphone],
            availableBytes: 1_000_000_000,
            durationMinutes: 30
        )
        #expect(!report.isSufficient)
        #expect(report.requiredBytes > report.availableBytes)
        #expect(report.message.contains("磁盘空间不足"))
    }

    @Test("Style 旧版 5 字段 JSON 向后兼容，新字段使用安全默认值")
    func styleDecodesLegacyFiveFieldJSON() throws {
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
        #expect(style.cursorEnabled == true)
        #expect(style.clickEffectEnabled == true)
        #expect(style.keystrokeOverlayEnabled == false)
    }
}
