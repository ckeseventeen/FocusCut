import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Testing

/// 覆盖手动时间线操作、LLM 设置校验与 AppRuntimeBridge 外部导入全流程。
@MainActor
@Suite("TimelineAndSettingsTests")
struct TimelineAndSettingsTests {

    private func makeWorkspace() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fc-tl-settings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("EditorModel: 在播放头切开片段、新增/调倍/删除缩放、剪除片段防全删与撤销")
    func manualTimelineEditingOperations() {
        var proj = SampleSpec.project
        proj.sourceDurationUs = 10_000_000
        let initialTimeline = Timeline(segments: [
            Segment(id: "seg_0001", sourceStartUs: 0, sourceEndUs: 10_000_000, status: .keep, layout: .macWithPip)
        ])
        let model = EditorModel(
            project: proj,
            timeline: initialTimeline,
            transcript: Transcript(language: "zh", model: "none", words: [])
        )

        // 1) 在播放头切开
        model.playheadUs = 4_000_000
        model.splitSegmentAtPlayhead()
        #expect(model.timeline.segments.count == 2)
        #expect(model.timeline.segments[0].sourceEndUs == 4_000_000)
        #expect(model.timeline.segments[1].sourceStartUs == 4_000_000)

        // 2) 新增缩放并调倍、删除
        model.playheadUs = 2_000_000
        model.addZoomAtPlayhead(scale: 1.8)
        #expect(model.timeline.zooms.count == 1)
        let zoomID = model.timeline.zooms[0].id
        model.setZoomScale(id: zoomID, scale: 2.4)
        #expect(abs(model.timeline.zooms[0].scale - 2.4) < 1e-6)

        // 3) 剪除首段会自动删掉落入其中的缩放
        model.toggleSegmentCut(segmentID: "seg_0001")
        #expect(model.timeline.segments[0].status == .cut)
        #expect(model.timeline.zooms.isEmpty)

        // 4) 仅剩最后一段 keep 时阻止全删
        let lastSegID = model.timeline.segments[1].id
        model.toggleSegmentCut(segmentID: lastSegID)
        #expect(model.timeline.segments[1].status == .keep)
        #expect(model.pipelineMessage?.contains("至少需保留") == true)

        // 5) 撤销逐步恢复
        model.undo()
        #expect(model.timeline.segments[0].status == .keep)
        #expect(model.timeline.zooms.count == 1)
    }

    @Test("EditorModel: 缩放可逐级缩小至恢复 1.0×、放大与新增，且每步可撤销")
    func zoomScaleCanStepDownAndUp() {
        var proj = SampleSpec.project
        proj.sourceDurationUs = 10_000_000
        let model = EditorModel(
            project: proj,
            timeline: Timeline(segments: [
                Segment(id: "seg_0001", sourceStartUs: 0, sourceEndUs: 10_000_000, status: .keep, layout: .macWithPip)
            ]),
            transcript: Transcript(language: "zh", model: "none", words: [])
        )
        model.playheadUs = 2_000_000
        model.zoomInOrAddAtPlayhead()
        #expect(model.timeline.zooms.count == 1)
        let zoomID = model.timeline.zooms[0].id
        #expect(model.activeZoom?.id == zoomID)
        #expect(abs(model.timeline.zooms[0].scale - AppConstants.zoomDefaultScale) < 1e-6)

        // 播放头已在缩放内，再次点 + 会放大一档（1.6 -> 1.8）
        model.zoomInOrAddAtPlayhead()
        #expect(model.timeline.zooms.count == 1)
        #expect(abs(model.timeline.zooms[0].scale - 1.8) < 1e-6)

        // 逐级缩小：1.8 -> 1.6 -> 1.4 -> 1.2 -> 1.0（移除缩放恢复原大小）
        model.stepZoomScale(id: zoomID, direction: -1)
        #expect(abs(model.timeline.zooms[0].scale - 1.6) < 1e-6)
        model.stepZoomScale(id: zoomID, direction: -1)
        #expect(abs(model.timeline.zooms[0].scale - 1.4) < 1e-6)
        model.stepZoomScale(id: zoomID, direction: -1)
        #expect(abs(model.timeline.zooms[0].scale - 1.2) < 1e-6)
        model.stepZoomScale(id: zoomID, direction: -1)
        #expect(model.timeline.zooms.isEmpty)

        // ⌘Z 撤销可恢复 1.2× 缩放
        model.undo()
        #expect(model.timeline.zooms.count == 1)
        #expect(abs(model.timeline.zooms[0].scale - 1.2) < 1e-6)
    }

    @Test("LLMSettingsModel: 拒绝不安全明文 HTTP 外网、校验空模型名并触发保存/清除回调")
    func llmSettingsValidationAndCallbacks() {
        var saved: (String, String, String)?
        var cleared = false

        let model = LLMSettingsModel(hasSavedAPIKey: false)
        model.onSave = { endpoint, modelName, keyDraft in
            saved = (endpoint, modelName, keyDraft)
            return .success("已保存")
        }
        model.onClearKey = {
            cleared = true
            return .success("已清除")
        }

        model.endpointURLString = "http://api.example.com/v1/chat/completions"
        model.save()
        #expect(model.isStatusError)
        #expect(saved == nil)

        // 本机代理允许 HTTP
        model.endpointURLString = "http://127.0.0.1:11434/v1/chat/completions"
        model.modelName = "qwen2.5"
        model.apiKeyDraft = "sk-local-test"
        model.save()
        #expect(!model.isStatusError)
        #expect(model.hasSavedAPIKey)
        #expect(model.apiKeyDraft.isEmpty)
        #expect(saved?.1 == "qwen2.5")

        model.clearKey()
        #expect(cleared)
        #expect(!model.hasSavedAPIKey)
    }

    @Test("AppRuntimeBridge: 拖放 PNG 导入新建工程、追加壁纸并渲染非空预览帧、closeCurrentProject 退回工程库")
    func bridgeExternalImageImportAndPreviewRender() async throws {
        let ws = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: ws) }

        let imageURL = ws.appendingPathComponent("slide.png")
        let wallpaperURL = ws.appendingPathComponent("bg.png")
        try writeSolidPNG(at: imageURL, width: 800, height: 600, r: 0.1, g: 0.5, b: 0.9)
        try writeSolidPNG(at: wallpaperURL, width: 800, height: 600, r: 0.8, g: 0.6, b: 0.2)

        let bridge = AppRuntimeBridge(workspaceDirectory: ws)
        #expect(bridge.editingPackage == nil)

        bridge.handleDroppedURLs([imageURL])

        let opened = await waitUntil(timeoutMs: 8_000) {
            bridge.editingPackage != nil && bridge.editorModel.previewFrameImage != nil
        }
        #expect(opened)
        #expect(bridge.projectListModel.projects.count == 1)

        bridge.editorModel.playheadUs = 3_500_000
        bridge.attachMedia(url: wallpaperURL, role: .wallpaper)
        let attachedWallpaper = await waitUntil(timeoutMs: 8_000) {
            bridge.editorModel.style.wallpaper.hasPrefix("assets/wallpaper_")
        }
        #expect(attachedWallpaper)
        #expect(bridge.editorModel.playheadUs == 3_500_000)

        bridge.closeCurrentProject()
        #expect(bridge.editingPackage == nil)
    }

    @Test("工程存储目录可切换、自动创建、校验文件并同步刷新设置状态")
    @MainActor
    func workspaceDirectorySwitchAndValidation() throws {
        let wsA = try makeWorkspace()
        let wsBParent = try makeWorkspace()
        defer {
            try? FileManager.default.removeItem(at: wsA)
            try? FileManager.default.removeItem(at: wsBParent)
        }

        let bridge = AppRuntimeBridge(workspaceDirectory: wsA)
        #expect(bridge.workspaceDirectory == wsA.standardizedFileURL)
        #expect(bridge.llmSettingsModel.workspacePath == wsA.standardizedFileURL.path)

        let newDir = wsBParent.appendingPathComponent("02-录制-FocusCut", isDirectory: true)
        let okResult = bridge.setWorkspaceDirectory(newDir)
        if case .failure(let err) = okResult {
            Issue.record("预期切换成功，但失败：\(err.localizedDescription)")
        }
        #expect(FileManager.default.fileExists(atPath: newDir.path))
        #expect(bridge.workspaceDirectory == newDir.standardizedFileURL)
        #expect(bridge.llmSettingsModel.workspacePath == newDir.standardizedFileURL.path)

        let plainFile = wsBParent.appendingPathComponent("not-a-dir.txt")
        try Data("x".utf8).write(to: plainFile)
        let failResult = bridge.setWorkspaceDirectory(plainFile)
        if case .success = failResult {
            Issue.record("预期传入普通文件应失败")
        }
        #expect(bridge.workspaceDirectory == newDir.standardizedFileURL)

        bridge.llmSettingsModel.onChooseWorkspaceDirectory = { wsA }
        bridge.llmSettingsModel.chooseWorkspaceDirectory()
        #expect(bridge.workspaceDirectory == wsA.standardizedFileURL)
        #expect(!bridge.llmSettingsModel.isStatusError)
        #expect(bridge.llmSettingsModel.statusMessage?.contains(wsA.lastPathComponent) == true)
    }

    private func waitUntil(
        timeoutMs: Int = 6_000,
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1_000.0)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return condition()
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
}
