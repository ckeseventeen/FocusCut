import Foundation
import Testing
@testable import FocusCutCore

@Suite("Teleprompter & ScriptDocument Tests")
struct TeleprompterTests {

    @Test("ScriptDocument 解析 Markdown 章节、句子、技术术语与提纲关键词")
    func parseMarkdownScript() {
        let md = """
        # FocusCut 演示
        今天我们展示 ScreenCaptureKit 多源分轨录屏！
        ## 核心机制
        所有剪辑决策原子写入 timeline.json，原始素材永不修改。
        """
        let doc = ScriptDocument.parse(markdown: md, mode: .script)

        #expect(doc.title == "FocusCut 演示")
        #expect(doc.chapters == ["FocusCut 演示", "核心机制"])
        #expect(doc.sentences.count == 2)
        #expect(doc.sentences[0].chapterTitle == "FocusCut 演示")
        #expect(doc.sentences[1].chapterTitle == "核心机制")
        #expect(doc.technicalVocabulary.contains("ScreenCaptureKit"))
        #expect(doc.technicalVocabulary.contains("timeline.json"))
        #expect(!doc.sentences[0].cueKeywords.isEmpty)
    }

    @Test("语音锚点匹配支持口语化换词推进，自由发挥自动悬停，说回原稿瞬间回接")
    func offScriptHoldAndReentryStateMachine() {
        let md = """
        # 开场
        先打开 ScreenCaptureKit 进行分轨录屏。
        接下来介绍 Vision 本地人像抠图效果。
        最后把决策原子写入 timeline.json 完成导出。
        """
        let doc = ScriptDocument.parse(markdown: md, mode: .script)
        var engine = PrompterAlignmentEngine(document: doc, startTimeUs: 0)

        // 1. 口语化换词（未逐字念，但命中核心锚点），正常推进到下一句。
        let step1 = engine.processSpokenSegment("咱先打开 ScreenCaptureKit 分轨录屏", atUs: 1_000_000)
        #expect(step1.didAdvance == true)
        #expect(engine.state == .tracking(sentenceIndex: 1))

        // 2. 自由发挥插话超过 2.5 秒未命中任何锚点，状态进入 holdingOffScript（暂停滚屏不乱跑）。
        let step2 = engine.processSpokenSegment("顺便提一句今天天气不错大家喝杯咖啡", atUs: 4_000_000)
        #expect(step2.didAdvance == false)
        #expect(engine.state.isHoldingOffScript == true)
        #expect(engine.state.currentSentenceIndex == 1)

        // 3. 演讲者跳过第 2 句直接说回第 3 句的核心锚点，立刻回接并闭合自由发挥区间。
        let step3 = engine.processSpokenSegment("最后写入 timeline.json 完成导出", atUs: 8_000_000)
        #expect(step3.didReenterFromOffScript == true)
        #expect(engine.state == .tracking(sentenceIndex: 2))

        let telemetry = engine.finish(atUs: 10_000_000)
        #expect(telemetry.offScriptIntervals.count == 1)
        #expect(telemetry.offScriptIntervals[0] == OffScriptInterval(startUs: 1_000_000, endUs: 8_000_000))
        #expect(telemetry.anchorHits.count == 2)
    }

    @Test("ProjectPackage 原子读写 script.json 与 prompter_telemetry.json 往返一致")
    func projectPackageScriptRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fc-script-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let pkg = ProjectPackage(root: tempDir)
        let doc = ScriptDocument.parse(markdown: "# 章节一\n测试 timeline.json 原子落盘。", mode: .cueCards)
        let telemetry = PrompterTelemetry(
            anchorHits: [PrompterAnchorHit(sentenceIndex: 0, matchedAnchor: "timeline.json", timeUs: 1_200_000)],
            offScriptIntervals: [OffScriptInterval(startUs: 2_000_000, endUs: 5_000_000)],
            chapterMarkers: [PrompterChapterMarker(title: "章节一", timeUs: 0)]
        )

        try pkg.saveScript(doc)
        try pkg.savePrompterTelemetry(telemetry)

        let loadedDoc = try pkg.loadScript()
        let loadedTelemetry = try pkg.loadPrompterTelemetry()
        #expect(loadedDoc == doc)
        #expect(loadedTelemetry == telemetry)
    }
}
