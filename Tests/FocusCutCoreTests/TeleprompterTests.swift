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

    @Test("累计转写流滑窗：不会因旧句锚点反复命中而卡死在 tracking，且支持重置续接")
    func cumulativeTranscriptHoldReentryAndReset() {
        let md = """
        # 开场
        先打开 ScreenCaptureKit 进行分轨录屏。
        接下来介绍 Vision 本地人像抠图效果。
        最后把决策原子写入 timeline.json 完成导出。
        """
        let doc = ScriptDocument.parse(markdown: md, mode: .script)
        var engine = PrompterAlignmentEngine(document: doc, startTimeUs: 0)

        let t1 = "先打开 ScreenCaptureKit 进行分轨录屏"
        let r1 = engine.processCumulativeTranscript(t1, atUs: 1_000_000)
        #expect(r1.didAdvance == true)
        #expect(engine.state == .tracking(sentenceIndex: 1))

        // 累计全文仍包含第 1 句锚点，但新增内容全是自由发挥（短插话 + 超过 2.5s）。
        let t2 = t1 + "顺便聊聊今天咖啡不错"
        let r2 = engine.processCumulativeTranscript(t2, atUs: 4_000_000)
        #expect(r2.didAdvance == false)
        #expect(engine.state.isHoldingOffScript == true)
        #expect(engine.state.currentSentenceIndex == 1)

        // 说回第 3 句时立即回接并记录自由发挥区间。
        let t3 = t2 + "最后写入 timeline.json 完成导出"
        let r3 = engine.processCumulativeTranscript(t3, atUs: 7_500_000)
        #expect(r3.didReenterFromOffScript == true)
        #expect(engine.state == .tracking(sentenceIndex: 2))

        // 模拟语音会话重启重置游标后，仍能处理新的累计流。
        engine.resetSpeechStream()
        let r4 = engine.processCumulativeTranscript("这里继续自由补充一点背景", atUs: 11_000_000)
        #expect(r4.state.isHoldingOffScript == true)
    }

    @Test("超长无句号口播稿按逗号软拆分，常规短句保持完整不拆散")
    func overlongCommaSentenceSoftSplit() {
        let normal = "今天我们演示 FocusCut 的多源分轨录屏功能，支持后期无损调整。"
        let longRunOn = "首先我们把屏幕录制和摄像头全部勾选好并且确认麦克风输入正常，接着打开需要演示的代码仓库展示整个目录结构和核心模块职责，最后再回到剪辑台通过逐字稿直接删掉口误并一键导出高清成片。"
        let doc = ScriptDocument.parse(markdown: "\(normal)\n\(longRunOn)")

        #expect(doc.sentences.first?.text == normal)
        #expect(doc.sentences.count >= 3)
        #expect(doc.sentences.dropFirst().map(\.text).joined() == longRunOn)
    }
}
