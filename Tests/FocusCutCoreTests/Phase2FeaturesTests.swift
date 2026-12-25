import Foundation
import Testing
@testable import FocusCutCore

@Suite("Phase 2: Obsidian 脚本库、UI Callout、人像磨皮样式与 BGM 自动闪避测试")
struct Phase2FeaturesTests {

    @Test("ScriptLibraryScanner 递归扫描子目录、跳过模板/隐藏目录并剔除 YAML Frontmatter")
    func scanObsidianScriptsAndStripFrontmatter() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("fc-obsidian-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let ipDir = root.appendingPathComponent("个人IP", isDirectory: true)
        let lolDir = root.appendingPathComponent("峡谷思辨", isDirectory: true)
        let tplDir = root.appendingPathComponent("00-模板", isDirectory: true)
        let hiddenDir = root.appendingPathComponent(".obsidian", isDirectory: true)
        for dir in [ipDir, lolDir, tplDir, hiddenDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let note1 = ipDir.appendingPathComponent("01-AI剪辑.md")
        let note2 = lolDir.appendingPathComponent("02-版本复盘.md")
        let ignored1 = tplDir.appendingPathComponent("template.md")
        let ignored2 = hiddenDir.appendingPathComponent("workspace.md")

        let contentWithYAML = """
        ---
        title: AI 剪辑脚本
        tags: [focuscut, workflow]
        ---
        # 第一章 开场
        今天演示自动剪辑。
        """
        try contentWithYAML.write(to: note1, atomically: true, encoding: .utf8)
        try "# 峡谷思辨\n欢迎收听本期播客。".write(to: note2, atomically: true, encoding: .utf8)
        try "tpl".write(to: ignored1, atomically: true, encoding: .utf8)
        try "cfg".write(to: ignored2, atomically: true, encoding: .utf8)

        let scanned = ScriptLibraryScanner.scanScripts(in: root)
        #expect(scanned.count == 2)
        #expect(Set(scanned.map(\.folder)) == ["个人IP", "峡谷思辨"])

        let cleaned = try ScriptLibraryScanner.loadScriptMarkdown(from: note1)
        #expect(!cleaned.contains("tags:"))
        #expect(cleaned.hasPrefix("# 第一章 开场"))
    }

    @Test("CalloutAnnotation 坐标校验与 ProjectPackage 原子读写一致")
    func calloutValidationAndRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("fc-callout-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let pkg = ProjectPackage(root: root)

        let valid = CalloutAnnotation(
            id: "callout_0001",
            sourceStartUs: 1_000_000,
            sourceEndUs: 4_000_000,
            x: 0.2, y: 0.3, width: 0.25, height: 0.1,
            style: .highlightBox,
            text: "点击此处开启直连",
            colorHex: "#38BDF8"
        )
        let invalid = CalloutAnnotation(
            id: "bad",
            sourceStartUs: 5_000_000,
            sourceEndUs: 2_000_000,
            x: 0.9, y: 0.9, width: 0.5, height: 0.5
        )
        #expect(valid.isValid)
        #expect(!invalid.isValid)

        try pkg.saveCallouts([valid])
        let loaded = try pkg.loadCallouts()
        #expect(loaded == [valid])
    }

    @Test("AudioDuckingMixer 在人声说话段平滑压低 BGM，无人声段保持原音量")
    func audioDuckingAttenuatesOnlyDuringSpeech() {
        let rate = 48_000
        let totalFrames = rate * 3 // 3 秒
        // 恒定幅值背景音乐
        let bgSamples = (0..<totalFrames).map { i -> Int32 in
            Int32((sin(Double(i) * 2.0 * .pi * 220.0 / Double(rate)) * 4_000_000.0).rounded())
        }
        // 仅在 1.0s..2.0s 有人声
        let speechSamples = (0..<totalFrames).map { i -> Int32 in
            if i >= rate && i < rate * 2 {
                return Int32((sin(Double(i) * 2.0 * .pi * 440.0 / Double(rate)) * 5_000_000.0).rounded())
            }
            return 0
        }

        let bg = PCMWaveFile(sampleRate: rate, channels: 1, bitsPerSample: 24, samples: bgSamples)
        let speech = PCMWaveFile(sampleRate: rate, channels: 1, bitsPerSample: 24, samples: speechSamples)
        let ducked = AudioDuckingMixer.duck(background: bg, againstSpeech: speech)

        func rms(in samples: [Int32], range: Range<Int>) -> Double {
            let sum = samples[range].reduce(0.0) { acc, s in acc + Double(s) * Double(s) }
            return sqrt(sum / Double(range.count))
        }

        let introBefore = rms(in: bg.samples, range: 0..<(rate / 2))
        let introAfter = rms(in: ducked.samples, range: 0..<(rate / 2))
        let duringSpeechBefore = rms(in: bg.samples, range: (rate + 12_000)..<(rate * 2 - 4_000))
        let duringSpeechAfter = rms(in: ducked.samples, range: (rate + 12_000)..<(rate * 2 - 4_000))

        // 无人声开场几乎不衰减（> 95% 原音量）
        #expect(introAfter > introBefore * 0.95)
        // 人声段显著压低（-12 dB ≈ 0.25×，实测应 < 0.38×）
        #expect(duringSpeechAfter < duringSpeechBefore * 0.38)
    }

    @Test("Style 旧版 JSON 缺省解码 portraitBeautyEnabled 与 autoDuckBgmEnabled 为 false")
    func styleNewFlagsBackwardCompat() throws {
        let json = """
        {"wallpaper":"gradient_midnight","paddingPx":60,"cornerRadiusPx":20,"portraitMode":"circle","iosBezelEnabled":false}
        """
        let style = try JSONDecoder().decode(Style.self, from: Data(json.utf8))
        #expect(style.portraitBeautyEnabled == false)
        #expect(style.autoDuckBgmEnabled == false)
    }

    @Test("SpeechChunkPlanner 沿静音中点切分长音频为 ≤40s 片段，避免 Apple 语音识别截断丢段")
    func speechChunkPlannerSplitsLongAudioAtSilences() {
        let durationUs: Int64 = 120_000_000 // 2 分钟
        let silences = [
            Silence(startUs: 32_000_000, endUs: 34_000_000), // 中点 33s
            Silence(startUs: 70_000_000, endUs: 72_000_000)  // 中点 71s
        ]
        let chunks = SpeechChunkPlanner.planChunks(durationUs: durationUs, silences: silences, maxChunkUs: 40_000_000)
        #expect(chunks.count == 4)
        #expect(chunks[0] == TimeRange(startUs: 0, endUs: 33_000_000))
        #expect(chunks[1] == TimeRange(startUs: 33_000_000, endUs: 71_000_000))
        #expect(chunks[2] == TimeRange(startUs: 71_000_000, endUs: 111_000_000))
        #expect(chunks[3] == TimeRange(startUs: 111_000_000, endUs: 120_000_000))
        let allUnderLimit = chunks.allSatisfy { $0.durationUs <= 40_000_000 }
        #expect(allUnderLimit)
    }
}
