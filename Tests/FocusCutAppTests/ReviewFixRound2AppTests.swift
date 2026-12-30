import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Testing

/// 第二轮审查修复 App 集成回归测试（LLM 提取与重试、撤销不卡死、PreviewRenderWorker 防串图、RecordingSession 样式护栏）。
@MainActor
@Suite("ReviewFixRound2AppTests")
struct ReviewFixRound2AppTests {

    private func makeWorkspace() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fc-r2-app-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeSolidPNG(at url: URL, width: Int, height: Int, r: CGFloat, g: CGFloat, b: CGFloat) throws {
        let cg = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        cg.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
        cg.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = cg.makeImage()!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
    }

    private func sampleRGBA(in image: CGImage, xFraction: Double, yFraction: Double) -> (r: UInt8, g: UInt8, b: UInt8) {
        let x = max(0, min(image.width - 1, Int((Double(image.width) * xFraction).rounded())))
        let y = max(0, min(image.height - 1, Int((Double(image.height) * yFraction).rounded())))
        var pixel = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return (pixel[0], pixel[1], pixel[2])
    }

    private func regionBytes(in image: CGImage, topFraction: Double, heightFraction: Double) -> [UInt8] {
        let w = image.width
        let h = max(1, Int((Double(image.height) * heightFraction).rounded()))
        let yOffset = Int((Double(image.height) * topFraction).rounded())
        var buffer = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(
            data: &buffer, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(image, in: CGRect(x: 0, y: -(image.height - yOffset - h), width: w, height: image.height))
        return buffer
    }

    @Test("OpenAICompatibleLLMClient: 平衡 JSON 提取忽略前后说明里的花括号并保留字符串内花括号")
    func stripMarkdownJSONFenceHandlesProseBraces() {
        let raw = "说明：{示例}\n```json\n{\"summary\":\"保留 {demo} 文本\",\"actions\":[]}\n```\n备注：{结束}"
        let extracted = OpenAICompatibleLLMClient.stripMarkdownJSONFence(raw)
        #expect(extracted == "{\"summary\":\"保留 {demo} 文本\",\"actions\":[]}")

        let plain = "注：{无关} 如下：{\"summary\":\"ok {v}\",\"actions\":[]} 附：{尾}"
        #expect(OpenAICompatibleLLMClient.stripMarkdownJSONFence(plain) == "{\"summary\":\"ok {v}\",\"actions\":[]}")
    }

    @Test("RoughCutService.runLLMRoughCut: 网络重试不污染提示词，空变更不写多余快照")
    func llmRetryPromptIsolationAndNoOpSkipsSnapshot() async throws {
        let ws = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: ws) }
        let pkg = ProjectPackage(root: ws.appendingPathComponent("llm-retry.focuscut", isDirectory: true))
        _ = try SampleGenerator.generate(at: pkg.root)

        actor FlakyNoOpProvider: LLMProvider {
            var prompts: [String] = []
            func generateRoughCut(_ request: RoughCutRequest) async throws -> RoughCutSuggestion {
                prompts.append(request.instructions)
                if prompts.count == 1 {
                    throw LLMError.networkFailed("HTTP 502 Bad Gateway")
                }
                return RoughCutSuggestion(actions: [], summary: "无需删改")
            }
        }

        let provider = FlakyNoOpProvider()
        let report = try await RoughCutService.runLLMRoughCut(package: pkg, provider: provider)
        let prompts = await provider.prompts
        #expect(prompts.count == 2)
        #expect(!prompts[1].contains("上次返回未通过校验"))
        #expect(prompts[1] == prompts[0])
        #expect(report.summary == "无需删改")
        #expect(try TimelineSnapshotStore(package: pkg).listSnapshots().isEmpty)
    }

    @Test("EditorModel: 缺失初始 timeline.json 外部提交不卡死撤销栈，renameWord 清空 snapshotStore 重做栈")
    func editorUndoJournalSafetyAndRedoClearing() throws {
        let ws = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: ws) }
        let pkg = ProjectPackage(root: ws.appendingPathComponent("undo-safe.focuscut", isDirectory: true))
        for dir in [pkg.mediaDirectory, pkg.dataDirectory, pkg.historyDirectory, pkg.derivedDirectory] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        var project = SampleSpec.project
        project.sourceDurationUs = 10_000_000
        let initialCorner = project.style.cornerRadiusPx
        let fallbackTimeline = Timeline(segments: [
            Segment(id: "seg_0001", sourceStartUs: 0, sourceEndUs: 10_000_000, status: .keep, layout: .macWithPip)
        ])
        let transcript = Transcript(language: "zh", model: "test", words: [
            Word(text: "旧词", startUs: 200_000, endUs: 600_000, confidence: 0.95)
        ])
        try pkg.writeJSON(project, to: pkg.projectJSON)
        try pkg.writeJSON(transcript, to: pkg.transcriptJSON)

        let editor = EditorModel(project: project, timeline: fallbackTimeline, transcript: transcript, package: pkg)
        editor.updateStyle { $0.cornerRadiusPx = 36 }
        #expect(editor.style.cornerRadiusPx == 36)

        // 模拟首次落盘 timeline.json 未生成 history 快照。
        try pkg.writeJSON(fallbackTimeline, to: pkg.timelineJSON)
        editor.replaceTimelineFromDisk(fallbackTimeline, snapshotCreated: false)
        editor.undo()
        #expect(editor.style.cornerRadiusPx == initialCorner)

        // 防御性测试：即使外部异常塞入幽灵 .timelineDisk，undo 也会弹出它而不永久堵死。
        editor.updateStyle { $0.cornerRadiusPx = 28 }
        editor.undoJournal.append(.timelineDisk)
        editor.undo()
        editor.undo()
        #expect(editor.style.cornerRadiusPx == initialCorner)

        // renameWord 清空 snapshotStore 内存中的 redoStack。
        var zoomed = fallbackTimeline
        zoomed.zooms.append(Zoom(id: "z1", sourceStartUs: 1_000_000, sourceEndUs: 2_000_000, targetPoint: TargetPoint(x: 0.5, y: 0.5), scale: 1.8))
        editor.applyEdit { $0 = zoomed }
        editor.undo()
        #expect(editor.snapshotStore?.canRedo == true)
        editor.renameWord(at: 0, to: "新词")
        #expect(editor.snapshotStore?.canRedo == false)
    }

    @Test("PreviewRenderWorker: 同相对路径切换工程不串图，更新 script.json 刷新章节缓存")
    func previewWorkerIsolatesProjectsAndInvalidatesChapters() async throws {
        let ws = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: ws) }

        func buildProject(name: String, r: CGFloat, g: CGFloat, b: CGFloat, chapterTitle: String) throws -> (ProjectPackage, Project, Timeline) {
            let pkg = ProjectPackage(root: ws.appendingPathComponent("\(name).focuscut", isDirectory: true))
            for dir in [pkg.mediaDirectory, pkg.dataDirectory, pkg.historyDirectory, pkg.derivedDirectory] {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            try writeSolidPNG(at: pkg.mediaDirectory.appendingPathComponent("screen.png"), width: 320, height: 180, r: r, g: g, b: b)
            var project = SampleSpec.project
            project.sourceDurationUs = 4_000_000
            project.style.paddingPx = 0
            project.style.cornerRadiusPx = 0
            project.style.portraitMode = "off"
            project.style.cursorEnabled = false
            project.style.chapterBarEnabled = true
            project.style.subtitlesBurnEnabled = false
            project.tracks = [Track(id: "t_mac", type: .macScreen, file: "media/screen.png", startOffsetUs: 0)]
            let timeline = Timeline(segments: [
                Segment(id: "seg_0001", sourceStartUs: 0, sourceEndUs: 4_000_000, status: .keep, layout: .macWithPip)
            ])
            try pkg.writeJSON(project, to: pkg.projectJSON)
            try pkg.writeJSON(timeline, to: pkg.timelineJSON)
            try pkg.saveScript(ScriptDocument.parse(markdown: "# \(chapterTitle)\n正文。", title: chapterTitle))
            return (pkg, project, timeline)
        }

        let (pkgA, projA, tlA) = try buildProject(name: "A", r: 1, g: 0, b: 0, chapterTitle: "甲")
        let (pkgB, projB, tlB) = try buildProject(name: "B", r: 0, g: 0, b: 1, chapterTitle: "第一章非常长的标题用于校验刷新")

        let worker = PreviewRenderWorker()
        let imgA = try #require(await worker.render(PreviewRenderRequest(
            package: pkgA, project: projA, timeline: tlA, sourceUs: 500_000,
            events: [], smoothedCursorSamples: [], outputSize: CGSize(width: 320, height: 180)
        )))
        let pA = sampleRGBA(in: imgA, xFraction: 0.5, yFraction: 0.5)
        #expect(pA.r > 180 && pA.b < 60)

        let imgB = try #require(await worker.render(PreviewRenderRequest(
            package: pkgB, project: projB, timeline: tlB, sourceUs: 500_000,
            events: [], smoothedCursorSamples: [], outputSize: CGSize(width: 320, height: 180)
        )))
        let pB = sampleRGBA(in: imgB, xFraction: 0.5, yFraction: 0.5)
        #expect(pB.b > 180 && pB.r < 60)

        // 更新 pkgB 的 script.json 后，顶部章节条渲染应随新脚本失效重算。
        let topBefore = regionBytes(in: imgB, topFraction: 0.0, heightFraction: 0.25)
        try pkgB.saveScript(ScriptDocument.parse(markdown: "# 更新后的超长章节标题\n正文。", title: "更新后的超长章节标题"))
        let imgBAfter = try #require(await worker.render(PreviewRenderRequest(
            package: pkgB, project: projB, timeline: tlB, sourceUs: 500_000,
            events: [], smoothedCursorSamples: [], outputSize: CGSize(width: 320, height: 180)
        )))
        let topAfter = regionBytes(in: imgBAfter, topFraction: 0.0, heightFraction: 0.25)
        #expect(topBefore != topAfter)
    }

    @Test("RecordingSession.resolveInitialStyle: 未启用 iOS 采集时强制关闭 iosBezelEnabled")
    func recordingSessionForcesIOSBezelOffWithoutIOS() {
        var customStyle = SampleSpec.project.style
        customStyle.iosBezelEnabled = true
        let req = RecordingRequest(
            packageRoot: URL(fileURLWithPath: "/tmp/ios-bezel-check.focuscut"),
            configuration: CaptureConfiguration(),
            includeMacScreen: true,
            includeIOSScreen: false,
            includeCamera: false,
            includeMicrophone: false,
            initialStyle: customStyle
        )
        let resolved = RecordingSession.resolveInitialStyle(request: req, effectiveIncludeIOS: false)
        #expect(resolved.iosBezelEnabled == false)

        let enabledResolved = RecordingSession.resolveInitialStyle(request: req, effectiveIncludeIOS: true)
        #expect(enabledResolved.iosBezelEnabled == true)
    }
}
